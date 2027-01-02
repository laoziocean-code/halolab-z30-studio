# LGPL-2.1 Compliance & Library Replacement Guide (`rawler 0.8.0`)

HaloLab Z30 Studio is an open-source project released under the **MIT License**.

## LGPL-2.1-only Component

- **Component**: `rawler` `0.8.0` (Rust RAW image decoder, licensed under `LGPL-2.1-only`)
- **Upstream Source**: https://github.com/dnglab/dnglab (`rawler` crate)
- **Where Used**: Linked inside `z30_core_api.dll` (Windows) / `libz30_core_api.so` (Android) / `libz30_core_api.dylib` (macOS) for Nikon `.NEF` / RAW metadata parsing and 16-bit Bayer decoding.
- **Isolation**: The standalone portrait engine (`engines\portrait\halolab-portrait-engine.exe`) does **not** link or depend on `rawler`.

## User Rights under LGPL-2.1

In accordance with Sections 4 and 6 of the GNU Lesser General Public License v2.1:

1. **Corresponding Source**: The full source code of HaloLab Z30 Studio (including `rust/crates/z30_core_api` and `rust/crates/z30_raw_cull`) is publicly available alongside this release under the MIT License, and the exact `rawler 0.8.0` crate source is available from crates.io / `dnglab/dnglab`.
2. **Modify & Relink / Replace `z30_core_api.dll`**: Any user may modify `rawler` (or point `rust/crates/z30_raw_cull/Cargo.toml` to a patched `rawler` version), rebuild `z30_core_api.dll`, and replace the DLL in the portable application directory directly:
   ```powershell
   cargo build --manifest-path rust/Cargo.toml -p z30_core_api --release
   Copy-Item rust/target/release/z30_core_api.dll "<HaloLabZ30Studio>\z30_core_api.dll" -Force
   ```
3. **Reverse Engineering for Debugging**: Modification and reverse engineering for debugging modified versions of the LGPL library are explicitly permitted.

## License Text Reference

Full LGPL-2.1-only license text: https://www.gnu.org/licenses/old-licenses/lgpl-2.1.txt
See also `LICENSE` (MIT) and `THIRD_PARTY_NOTICES.md` in the application root directory, and `licenses\` for Microsoft DirectML and ONNX Runtime notices.
