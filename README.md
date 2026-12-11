# Windows isolated ACIS trial build

Only a patch of public upstream code and two synthetic torus fixtures are included. No private drawings, credentials, project database, or production plugin binary. Do not deploy the output directly.

Requires Windows, git, rustup, adequate RAM and disk, Internet to official repositories and Rust packages. Run on a fresh short directory:

powershell -NoProfile -File .\build_windows.ps1 -WorkRoot C:\CADTorusTrial

The script verifies the fixed public commit, lockfile and source hashes, pinned tool ZIP hashes, applies the patch, builds a WASM component and performs two synthetic test gates. The output remains review_only. The real seven failed parts and two previous successful controls must be tested on the original PC, including Gmsh independent checks, before any deployment. This kit has not been run on a new Windows environment.


Upstream: DraftCraft-DEV/acis-import-plugin (MIT OR Apache-2.0; fixed commit in build_manifest.json). This is a modified isolated trial, not an official release. Original license and notices are retained. The two generated fixtures are synthetic.
