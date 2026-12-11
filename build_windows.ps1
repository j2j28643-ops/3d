param(
 [string]$WorkRoot = 'C:\CADTorusTrial',
 [string]$RustVersion = '1.100.1'
)
$ErrorActionPreference = 'Stop'
$kit = $PSScriptRoot
$manifest = Get-Content (Join-Path $kit 'build_manifest.json') -Raw | ConvertFrom-Json
if (Test-Path $WorkRoot) { throw 'Choose a new, short Windows build directory.' }
New-Item -ItemType Directory -Path $WorkRoot | Out-Null
$repo = Join-Path $WorkRoot 'source'
$tools = Join-Path $WorkRoot 'tools'
$out = Join-Path $WorkRoot 'review_only'
New-Item -ItemType Directory -Path $tools,$out | Out-Null
Start-Transcript -Path (Join-Path $out 'build.log')
function Check-Exit([string]$Label) { if ($LASTEXITCODE -ne 0) { throw "$Label failed: $LASTEXITCODE" } }
function Normalized-Hash([string]$Path) {
 $s = [IO.File]::ReadAllText($Path).Replace(([string][char]13+[char]10),[string][char]10)
 $h = [Security.Cryptography.SHA256]::Create()
 try { return ([BitConverter]::ToString($h.ComputeHash([Text.Encoding]::UTF8.GetBytes($s)))).Replace('-','').ToLowerInvariant() } finally { $h.Dispose() }
}
function Download-PinnedZip([string]$Url,[string]$Hash,[string]$Name) {
 $zip = Join-Path $tools "$Name.zip"
 Invoke-WebRequest -UseBasicParsing -Uri $Url -OutFile $zip
 if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $Hash) { throw "Downloaded hash mismatch: $Name" }
 $dest = Join-Path $tools $Name
 Expand-Archive -LiteralPath $zip -DestinationPath $dest
 return $dest
}
try {
 & git -c core.autocrlf=false clone --no-checkout $manifest.upstream $repo
 Check-Exit 'clone'
 & git -C $repo -c core.autocrlf=false checkout --detach $manifest.commit
 Check-Exit 'checkout'
 if ((& git -C $repo rev-parse HEAD).Trim() -ne $manifest.commit) { throw 'commit mismatch' }
 $read = Join-Path $repo 'shared\acis\read.rs'
 if ((Normalized-Hash $read) -ne $manifest.original_normalized_sha256) { throw 'original source mismatch' }
 if ((Normalized-Hash (Join-Path $repo 'Cargo.lock')) -ne $manifest.cargo_lock_sha256) { throw 'Cargo.lock mismatch' }
 $lf = [string][char]10
 $crlf = [string][char]13+[char]10
 $utf8 = New-Object Text.UTF8Encoding($false)
 $patch = Join-Path $WorkRoot 'normalized.patch'
 [IO.File]::WriteAllText($patch,[IO.File]::ReadAllText((Join-Path $kit 'ring_torus.patch')).Replace($crlf,$lf),$utf8)
 [IO.File]::WriteAllText($read,[IO.File]::ReadAllText($read).Replace($crlf,$lf),$utf8)
 & git -C $repo -c core.autocrlf=false apply --check $patch
 Check-Exit 'patch check'
 & git -C $repo -c core.autocrlf=false apply $patch
 Check-Exit 'patch apply'
 if ((Normalized-Hash $read) -ne $manifest.patched_normalized_sha256) { throw 'patched source mismatch' }
 $w = Download-PinnedZip 'https://github.com/bytecodealliance/wasm-tools/releases/download/v1.264.0/wasm-tools-1.264.0-x86_64-windows.zip' '6426C58F28D0B835967E68A82F3B0D34E73371B5095DF0C58D4B374731FC2D45' 'wasmtools'
 $s = Download-PinnedZip 'https://github.com/tangency-labs/solidcraft/releases/download/v0.60.0/solidcraft-cli-0.60.0-windows-x64.zip' 'A23FB5F1071D560DC4CC7D3B533CCEFE141EA94B90B2877BB87A656467BADA56' 'solidcraft'
 $wasm = Get-ChildItem $w -Recurse -Filter wasm-tools.exe | Select-Object -First 1 -ExpandProperty FullName
 $cli = Get-ChildItem $s -Recurse -Filter solidcraft-cli.exe | Select-Object -First 1 -ExpandProperty FullName
 if (-not $wasm -or -not $cli) { throw 'Required tools not found' }
 & rustup toolchain install $RustVersion --profile minimal --target wasm32-unknown-unknown
 Check-Exit 'rust toolchain'
 $env:CARGO_HOME = Join-Path $WorkRoot 'cargo'
 $env:CARGO_BUILD_JOBS = '1'
 $env:CARGO_PROFILE_RELEASE_LTO = 'off'
 $env:CARGO_PROFILE_RELEASE_OPT_LEVEL = '1'
 $env:CARGO_PROFILE_RELEASE_CODEGEN_UNITS = '4'
 $env:CARGO_PROFILE_RELEASE_DEBUG = '0'
 Push-Location $repo
 try {
  & cargo "+$RustVersion" build --release --locked --target wasm32-unknown-unknown --jobs 1
  Check-Exit 'cargo build'
 } finally { Pop-Location }
 $module = Join-Path $repo 'target\wasm32-unknown-unknown\release\acis_importer.wasm'
 $plugin = Join-Path $out 'acis-importer'
 $tests = Join-Path $plugin 'tests'
 New-Item -ItemType Directory -Path $tests | Out-Null
 Copy-Item (Join-Path $repo 'acis-importer\plugin.json') $plugin
 foreach ($n in @('LICENSE-MIT','LICENSE-APACHE','NOTICE')) { Copy-Item (Join-Path $repo $n) $out }
 foreach ($n in @('synthetic_positive','synthetic_negative')) {
  Copy-Item (Join-Path $kit "$n.sat") $tests
  Copy-Item (Join-Path $kit "$n.json") $tests
 }
 & $wasm component new $module -o (Join-Path $plugin 'acis-importer.wasm')
 Check-Exit 'component'
 & $wasm validate (Join-Path $plugin 'acis-importer.wasm')
 Check-Exit 'wasm validation'
 & $cli plugin check $plugin
 Check-Exit 'plugin check'
 $raw = Join-Path $out 'synthetic_results'
 $report = & $cli plugin test $plugin --json --out $raw --require-cases
 $rc = $LASTEXITCODE
 $report | Set-Content (Join-Path $out 'synthetic_test.json') -Encoding UTF8
 if ($rc -ne 0) { throw 'Synthetic plugin tests failed; inspect review_only.' }
 $r = ($report -join [char]10) | ConvertFrom-Json
 if (@($r.cases).Count -ne 2 -or @($r.cases | Where-Object {$_.status -ne 'passed'}).Count -ne 0) { throw 'Synthetic test result gate failed' }
 foreach($n in @('synthetic_positive','synthetic_negative')){
  $measure = Join-Path $out "$n-measure.json"
  & $cli eval (Join-Path $raw "$n.sc") --json-out $measure --quiet
  Check-Exit 'synthetic eval'
  $v = Get-Content $measure -Raw | ConvertFrom-Json
  if ($v.body_count -ne 1 -or -not $v.bodies[0].closed -or [math]::Abs($v.total.volume_mm3 - 473.7410112522892) -gt .4737410113) { throw 'Synthetic volume gate failed' }
  $b = $v.bodies[0].bbox
  $lo = @(-8,-8,-2); $hi = @(8,8,2)
  for($i=0;$i -lt 3;$i++){
   if([math]::Abs($b.min[$i]-$lo[$i]) -gt .05 -or [math]::Abs($b.max[$i]-$hi[$i]) -gt .05){throw 'Synthetic bounding-box gate failed'}
  }
 }
 Get-FileHash (Join-Path $plugin 'acis-importer.wasm') | ConvertTo-Json | Set-Content (Join-Path $out 'wasm_hash.json') -Encoding UTF8
 'SYNTHETIC_PASS_LOCAL_REAL_DRAWING_VALIDATION_REQUIRED' | Set-Content (Join-Path $out 'STATUS.txt') -Encoding UTF8
} finally { Stop-Transcript }

