# Third-party notices

GymBuddy is developed by Panchajanyam. The project's own code and content are licensed under the
Apache License 2.0 (see `LICENSE` and `NOTICE`), Copyright 2026 Panchajanyam. This file lists the third-party software, models, data and assets GymBuddy uses, with their
licences. Each third-party component stays under its own licence; the full licence texts ship with each
package (pub cache, Python `*.dist-info`, Maven artifacts).

Checked on 2026-12-02 from `app/pubspec.lock`, `desktop/pubspec.lock`, `app/android/app/build.gradle.kts`,
`server/requirements.txt` (installed versions in the server venv), `tools/label_bench/requirements.txt`
(installed versions in the label venv) and the files under `app/assets/`, `assets/` and `docs/`.
Licences were read from each package's licence file or metadata.

Items marked **UNCLEAR** need a decision or a check by the maintainers before a public release; see
section 8.

## 1. Frameworks and runtimes

| Component | Licence | Notes |
|---|---|---|
| Flutter SDK and Dart SDK | BSD-3-Clause | App and control panel. The Flutter engine bundles further open-source components (Skia, ICU, HarfBuzz, FreeType, zlib and others); their notices are generated into every Flutter build (`flutter build ... ` adds the `NOTICES` file / "Licenses" page). |
| Material Icons font (bundled by Flutter, `uses-material-design: true`) | Apache-2.0 | Google. |
| Roboto font | Apache-2.0 | Not bundled by GymBuddy; Android supplies it. The golden tests load it from the Flutter SDK. |
| Python 3.11 | PSF-2.0 | Server runtime (not redistributed by this repository). |

## 2. Phone app and control panel: Dart / Flutter packages

All packages resolved in `app/pubspec.lock` and `desktop/pubspec.lock` (direct and transitive). Packages
only used on platforms GymBuddy does not ship (Linux, macOS, iOS, web plugin variants) are listed too,
because they are part of the lock files.

| Package | Version | Licence | Used by |
|---|---|---|---|
| archive | 4.3.0 | MIT | app |
| args | 2.7.0 | BSD-3-Clause | app, control panel |
| async | 2.13.1 | BSD-3-Clause | app, control panel |
| audioplayers | 6.8.1 | MIT | app, control panel |
| audioplayers_android | 5.3.0 | MIT | app, control panel |
| audioplayers_darwin | 6.5.0 | MIT | app, control panel |
| audioplayers_linux | 4.3.0 | MIT | app, control panel |
| audioplayers_platform_interface | 7.2.0 | MIT | app, control panel |
| audioplayers_web | 5.3.0 | MIT | app, control panel |
| audioplayers_windows | 4.4.1 | MIT | app, control panel |
| boolean_selector | 2.1.2 | BSD-3-Clause | app, control panel |
| characters | 1.4.1 | BSD-3-Clause | app, control panel |
| checked_yaml | 2.0.4 | BSD-3-Clause | app |
| cli_util | 0.4.2 | BSD-3-Clause | app |
| clock | 1.1.3 | Apache-2.0 | app, control panel |
| code_assets | 1.2.1 | BSD-3-Clause | app, control panel |
| collection | 1.19.1 | BSD-3-Clause | app, control panel |
| cross_file | 0.3.5+5 | BSD-3-Clause | app, control panel |
| crypto | 3.0.7 | BSD-3-Clause | app, control panel |
| cryptography | 2.9.0 | Apache-2.0 | app |
| csslib | 1.0.2 | BSD-3-Clause | app |
| dbus | 0.7.15 | MPL-2.0 | app |
| fake_async | 1.3.3 | Apache-2.0 | app, control panel |
| ffi | 2.2.0 | BSD-3-Clause | app, control panel |
| ffi_leak_tracker | 0.1.2 | BSD-3-Clause | app |
| file | 7.0.1 | BSD-3-Clause | app, control panel |
| file_selector | 1.1.0 | BSD-3-Clause | control panel |
| file_selector_android | 0.5.2+11 | Apache-2.0 | control panel |
| file_selector_ios | 0.5.3+6 | BSD-3-Clause | control panel |
| file_selector_linux | 0.9.4+1 | BSD-3-Clause | app, control panel |
| file_selector_macos | 0.9.5+1 | BSD-3-Clause | app, control panel |
| file_selector_platform_interface | 2.7.0 | BSD-3-Clause | app, control panel |
| file_selector_web | 0.9.5 | BSD-3-Clause | control panel |
| file_selector_windows | 0.9.3+6 | BSD-3-Clause | app, control panel |
| fixnum | 1.1.1 | BSD-3-Clause | app, control panel |
| flutter_launcher_icons | 0.14.4 | MIT | app |
| flutter_lints | 6.0.0 | BSD-3-Clause | app, control panel |
| flutter_plugin_android_lifecycle | 2.0.35 | BSD-3-Clause | app |
| flutter_secure_storage | 11.2.0 | BSD-3-Clause | app |
| flutter_secure_storage_darwin | 0.4.3 | BSD-3-Clause | app |
| flutter_secure_storage_linux | 3.0.3 | BSD-3-Clause | app |
| flutter_secure_storage_platform_interface | 2.1.1 | BSD-3-Clause | app |
| flutter_secure_storage_web | 2.1.1 | BSD-3-Clause | app |
| flutter_secure_storage_windows | 4.2.2 | BSD-3-Clause | app |
| geoclue | 0.1.1 | MPL-2.0 | app |
| geolocator | 14.1.1 | MIT | app |
| geolocator_android | 5.1.1+1 | MIT | app |
| geolocator_apple | 2.3.14 | MIT | app |
| geolocator_linux | 0.2.6 | MIT | app |
| geolocator_platform_interface | 4.4.0 | MIT | app |
| geolocator_web | 4.1.4 | MIT | app |
| geolocator_windows | 0.2.5 | MIT | app |
| glob | 2.2.0 | BSD-3-Clause | app |
| gsettings | 0.2.8 | MPL-2.0 | app |
| hooks | 2.0.2 | BSD-3-Clause | app, control panel |
| html | 0.15.7 | MIT | app |
| http | 1.6.0 | BSD-3-Clause | app, control panel |
| http_parser | 4.1.2 | BSD-3-Clause | app, control panel |
| image | 4.10.1 | MIT | app |
| image_picker | 1.2.3 | Apache-2.0 | app |
| image_picker_android | 0.8.13+25 | Apache-2.0 | app |
| image_picker_for_web | 3.1.1 | BSD-3-Clause | app |
| image_picker_ios | 0.8.13+9 | Apache-2.0 | app |
| image_picker_linux | 0.2.2 | BSD-3-Clause | app |
| image_picker_macos | 0.2.2+1 | BSD-3-Clause | app |
| image_picker_platform_interface | 2.11.1 | BSD-3-Clause | app |
| image_picker_windows | 0.2.2 | BSD-3-Clause | app |
| jni | 1.1.0 | BSD-3-Clause | app, control panel |
| jni_flutter | 1.0.3 | BSD-3-Clause | app, control panel |
| jni_util | 1.0.0 | BSD-3-Clause | app, control panel |
| json_annotation | 4.12.0 | BSD-3-Clause | app |
| leak_tracker | 11.0.2 | BSD-3-Clause | app, control panel |
| leak_tracker_flutter_testing | 3.0.10 | BSD-3-Clause | app, control panel |
| leak_tracker_testing | 3.0.2 | BSD-3-Clause | app, control panel |
| lints | 6.1.0 | BSD-3-Clause | app, control panel |
| logging | 1.3.0 | BSD-3-Clause | app, control panel |
| matcher | 0.12.20 | BSD-3-Clause | app, control panel |
| material_color_utilities | 0.13.0 | Apache-2.0 | app, control panel |
| meta | 1.18.3 | BSD-3-Clause | app, control panel |
| mime | 2.1.0 | BSD-3-Clause | app |
| mobile_scanner | 7.4.2 | BSD-3-Clause | app |
| native_toolchain_c | 0.19.2 | BSD-3-Clause | app |
| objective_c | 9.5.0 | BSD-3-Clause | app, control panel |
| package_config | 3.0.0 | BSD-3-Clause | app, control panel |
| package_info_plus | 10.2.2 | BSD-3-Clause | app |
| package_info_plus_platform_interface | 4.1.0 | BSD-3-Clause | app |
| path | 1.9.1 | BSD-3-Clause | app, control panel |
| path_provider | 2.1.6 | BSD-3-Clause | app, control panel |
| path_provider_android | 2.3.1 | BSD-3-Clause | app, control panel |
| path_provider_foundation | 2.6.0 | BSD-3-Clause | app, control panel |
| path_provider_linux | 2.2.2 | BSD-3-Clause | app, control panel |
| path_provider_platform_interface | 2.1.3 | BSD-3-Clause | app, control panel |
| path_provider_windows | 2.3.0 | BSD-3-Clause | app, control panel |
| petitparser | 7.0.2 | MIT | app |
| platform | 3.2.0 | BSD-3-Clause | app, control panel |
| plugin_platform_interface | 2.1.8 | BSD-3-Clause | app, control panel |
| posix | 6.5.2 | MIT | app |
| pub_semver | 2.2.1 | BSD-3-Clause | app, control panel |
| record | 7.1.1 | BSD-3-Clause | app |
| record_android | 2.2.0 | BSD-3-Clause | app |
| record_ios | 2.1.1 | BSD-3-Clause | app |
| record_linux | 2.1.2 | BSD-3-Clause | app |
| record_macos | 2.1.1 | BSD-3-Clause | app |
| record_platform_interface | 2.1.0 | BSD-3-Clause | app |
| record_use | 0.6.0 | BSD-3-Clause | app, control panel |
| record_web | 2.1.3 | BSD-3-Clause | app |
| record_windows | 2.3.0 | BSD-3-Clause | app |
| shared_preferences | 2.5.5 | BSD-3-Clause | app |
| shared_preferences_android | 2.4.28 | BSD-3-Clause | app |
| shared_preferences_foundation | 2.5.7 | BSD-3-Clause | app |
| shared_preferences_linux | 2.4.1 | BSD-3-Clause | app |
| shared_preferences_platform_interface | 2.4.2 | BSD-3-Clause | app |
| shared_preferences_web | 2.4.3 | BSD-3-Clause | app |
| shared_preferences_windows | 2.4.1 | BSD-3-Clause | app |
| source_span | 1.10.2 | BSD-3-Clause | app, control panel |
| sqflite | 2.4.4 | BSD-2-Clause | app |
| sqflite_android | 2.4.4 | BSD-2-Clause | app |
| sqflite_common | 2.5.13 | BSD-2-Clause | app |
| sqflite_common_ffi | 2.4.3 | BSD-2-Clause | app |
| sqflite_darwin | 2.4.4 | BSD-2-Clause | app |
| sqflite_platform_interface | 2.4.2 | BSD-2-Clause | app |
| sqlite3 | 3.5.2 | MIT | app |
| stack_trace | 1.12.2 | BSD-3-Clause | app, control panel |
| stream_channel | 2.1.4 | BSD-3-Clause | app, control panel |
| string_scanner | 1.4.1 | BSD-3-Clause | app, control panel |
| synchronized | 3.4.2 | MIT | app, control panel |
| term_glyph | 1.2.2 | BSD-3-Clause | app, control panel |
| test_api | 0.7.12 | BSD-3-Clause | app, control panel |
| typed_data | 1.4.0 | BSD-3-Clause | app, control panel |
| url_launcher | 6.3.3 | BSD-3-Clause | app |
| url_launcher_android | 6.3.33 | BSD-3-Clause | app |
| url_launcher_ios | 6.4.2 | BSD-3-Clause | app |
| url_launcher_linux | 3.2.3 | BSD-3-Clause | app |
| url_launcher_macos | 3.2.6 | BSD-3-Clause | app |
| url_launcher_platform_interface | 2.3.2 | BSD-3-Clause | app |
| url_launcher_web | 2.4.3 | BSD-3-Clause | app |
| url_launcher_windows | 3.1.6 | BSD-3-Clause | app |
| uuid | 4.6.0 | MIT | app, control panel |
| vector_math | 2.4.0 | BSD-3-Clause | app, control panel |
| video_player | 2.14.1 | BSD-3-Clause | app |
| video_player_android | 2.12.2 | BSD-3-Clause | app |
| video_player_avfoundation | 2.12.0 | BSD-3-Clause | app |
| video_player_platform_interface | 6.9.0 | BSD-3-Clause | app |
| video_player_web | 2.4.0 | BSD-3-Clause | app |
| vm_service | 15.3.0 | BSD-3-Clause | app, control panel |
| wakelock_plus | 1.8.0 | BSD-3-Clause | app |
| wakelock_plus_platform_interface | 1.7.0 | BSD-3-Clause | app |
| web | 1.1.1 | BSD-3-Clause | app, control panel |
| win32 | 6.4.0 | BSD-3-Clause | app |
| xdg_directories | 1.1.0 | BSD-3-Clause | app, control panel |
| xml | 7.0.1 | MIT | app |
| yaml | 3.1.4 | MIT | app, control panel |

`dbus`, `geoclue` and `gsettings` (MPL-2.0, file-level copyleft) are pulled in by `geolocator_linux`
only; MPL-2.0 allows use in projects under any licence as long as changes to those files themselves are
shared.

## 3. Phone app: Android libraries (Maven)

| Component | Version | Licence / terms | Notes |
|---|---|---|---|
| androidx.core:core | 1.13.1 | Apache-2.0 | FileProvider for the updater. |
| androidx.work:work-runtime | 2.9.1 | Apache-2.0 | Reminder ticks. |
| com.google.android.gms:play-services-location | 21.2.0 | Android Software Development Kit License / Google APIs Terms of Service (proprietary, free to use) | Geofencing (also used by `geolocator`). |
| com.google.mlkit:text-recognition (Google ML Kit) | 16.0.1 | ML Kit Terms of Service / Google APIs Terms of Service (proprietary, free to use) | On-device label reading; the Latin model is bundled in the APK. |
| com.google.android.gms:play-services-mlkit-subject-segmentation (Google ML Kit, beta) | 16.0.0-beta1 | ML Kit Terms of Service (proprietary, free to use; beta terms) | Product photo cut-out; model downloaded by Google Play services. |
| ML Kit barcode scanning (via `mobile_scanner`) | 17.3.0 / play-services 18.3.1 | ML Kit Terms of Service (proprietary, free to use) | Barcode scanning. |
| Kotlin standard library, AndroidX transitive libraries | - | Apache-2.0 | Pulled in by Flutter and the plugins. |

Google ML Kit and Google Play services are **not open source**. They may be used free of charge under
Google's terms, and the Play store "Data safety" form must describe them (see
`docs/play-store/DATA_SAFETY.md`). Anyone who needs a fully open-source build would have to replace them.

## 4. Server: Python packages

`server/requirements.txt` lists `fastapi`, `uvicorn`, `qrcode[pil]` and `mcp`; these are the versions
installed with them (plus optional `psutil`, listed in section 5).

| Package | Version | Licence |
|---|---|---|
| annotated-doc | 0.0.5 | MIT |
| annotated-types | 0.8.0 | MIT |
| anyio | 4.15.1 | MIT |
| attrs | 26.1.0 | MIT |
| certifi | 2026.7.22 | MPL-2.0 |
| cffi | 2.1.1 | MIT-0 |
| click | 8.5.0 | BSD-3-Clause |
| colorama | 0.4.6 | BSD |
| cryptography | 50.0.2 | Apache-2.0 OR BSD-3-Clause |
| fastapi | 0.142.2 | MIT |
| h11 | 0.16.0 | MIT |
| httpcore | 1.0.9 | BSD-3-Clause |
| httpx | 0.28.1 | BSD |
| httpx-sse | 0.4.3 | MIT |
| idna | 3.20 | BSD-3-Clause |
| jsonschema | 4.26.0 | MIT |
| jsonschema-specifications | 2025.9.1 | MIT |
| mcp | 1.30.0 | MIT |
| opentelemetry-api | 1.45.0 | Apache-2.0 |
| pillow | 12.3.0 | MIT-CMU |
| pycparser | 3.0 | BSD-3-Clause |
| pydantic | 2.13.5 | MIT |
| pydantic-settings | 2.15.0 | MIT |
| pydantic_core | 2.46.5 | MIT |
| PyJWT | 2.15.1 | MIT |
| python-dotenv | 1.2.4 | BSD-3-Clause |
| python-multipart | 0.0.32 | Apache-2.0 |
| pywin32 | 312 | PSF-2.0 |
| qrcode | 8.2 | BSD (package metadata also lists "Other/Proprietary"; the project licence file is BSD) |
| referencing | 0.37.0 | MIT |
| rpds-py | 2026.9.1 | MIT |
| sse-starlette | 3.5.0 | BSD-3-Clause |
| starlette | 1.7.0 | BSD-3-Clause |
| typing-inspection | 0.4.4 | MIT |
| typing_extensions | 4.16.0 | PSF-2.0 |
| uvicorn | 0.54.0 | BSD-3-Clause |

`pywin32` is installed on Windows only. `certifi` (MPL-2.0) is used unmodified.

## 5. Optional label engine (server-side OCR and cut-outs): Python packages and models

Installed in a separate venv from `tools/label_bench/requirements.txt`. Nothing here is in git.

| Package | Version | Licence |
|---|---|---|
| attrs | 26.1.0 | MIT |
| certifi | 2026.10.23 | MPL-2.0 |
| charset-normalizer | 3.5.2 | MIT |
| colorama | 0.4.6 | BSD |
| colorlog | 6.12.0 | MIT |
| flatbuffers | 25.12.19 | Apache-2.0 |
| idna | 3.20 | BSD-3-Clause |
| ImageIO | 2.38.1 | BSD-2-Clause |
| jsonschema | 4.26.0 | MIT |
| jsonschema-specifications | 2025.9.1 | MIT |
| lazy-loader | 0.6 | BSD-3-Clause |
| llvmlite | 0.50.0 | BSD-2-Clause |
| networkx | 3.6.1 | BSD-3-Clause |
| numba | 0.68.1 | BSD |
| numpy | 2.4.6 | BSD-3-Clause AND 0BSD AND MIT AND Zlib AND CC0-1.0 |
| omegaconf | 2.4.0 | BSD |
| onnxruntime | 1.31.1 | MIT |
| opencv-python | 5.0.0.93 | Apache-2.0 |
| opencv-python-headless | 5.0.0.93 | Apache-2.0 |
| packaging | 26.3 | Apache-2.0 OR BSD-2-Clause |
| pillow | 13.0.0 | MIT-CMU |
| platformdirs | 4.14.3 | MIT |
| pooch | 1.9.0 | BSD-3-Clause |
| protobuf | 7.36.2 | 3-Clause BSD |
| psutil | 7.2.2 | BSD-3-Clause |
| pyclipper | 1.4.0 | MIT |
| PyMatting | 1.1.16 | MIT |
| PyYAML | 6.0.3 | MIT |
| rapidocr | 3.10.0 | Apache-2.0 |
| rapidocr-onnxruntime | 1.4.4 | Apache-2.0 |
| referencing | 0.37.0 | MIT |
| rembg | 2.0.86 | MIT |
| requests | 2.34.2 | Apache-2.0 |
| rpds-py | 2026.9.1 | MIT |
| scikit-image | 0.26.0 | BSD |
| scipy | 1.17.1 | BSD |
| shapely | 2.2.0 | BSD-3-Clause |
| six | 1.17.0 | MIT |
| tifffile | 2026.3.3 | BSD-3-Clause |
| tqdm | 4.70.1 | MPL-2.0 AND MIT |
| typing_extensions | 4.16.0 | PSF-2.0 |
| urllib3 | 2.8.0 | MIT |

Machine-learning models (not in git, not downloaded by the server; see `docs/DEPLOY_JETSON.md` section 13):

| Model | Used by | Licence | Source |
|---|---|---|---|
| PP-OCRv6 small detection + recognition (ONNX) | RapidOCR | Apache-2.0 | PaddleOCR models, converted and distributed by the RapidOCR project |
| `u2net.onnx` (U^2-Net) | rembg cut-out | Apache-2.0 | U-2-Net project (Qin et al.), released through rembg's GitHub releases |
| `isnet-general-use.onnx` (IS-Net / DIS) | rembg benchmark only | Apache-2.0 | DIS project (Qin et al.), released through rembg's GitHub releases |

## 6. External tools (not redistributed)

| Tool | Licence | How it is used |
|---|---|---|
| cloudflared | Apache-2.0 | Optional quick tunnel. Downloaded by the user from Cloudflare's releases (`tools/cloudflared/README.md`); the executable is not in git. Cloudflare's service terms apply to the tunnel service itself. |
| Tailscale | BSD-3-Clause (client) | Optional; detected if the user installed it. Tailscale's service terms apply. |
| Android platform-tools (adb) | Android SDK License | Optional, control panel Phone (USB) tab; installed by the user. |
| uv (deploy kit) | Apache-2.0 OR MIT | Linux deploy kit installs Python with it. |

## 7. Data and services

| Data | Licence | Attribution / rules |
|---|---|---|
| **Open Food Facts** product data (looked up live by barcode; nothing bundled) | Database: Open Database License (ODbL) 1.0. Individual contents: Database Contents License (DbCL) 1.0. Product images: Creative Commons Attribution-ShareAlike (CC BY-SA). | The app must credit Open Food Facts wherever their data is shown (the app uses "Data from Open Food Facts (ODbL)", `app/lib/off_api.dart`, and "Source: Open Food Facts" on product screens). If a database derived from Open Food Facts data is ever published or shared (for example a server's product cache), it must be shared under ODbL. Images shown or re-shared need CC BY-SA attribution and the same licence. Requests must send a custom User-Agent (see `docs/OPEN_FOOD_FACTS.md`). |
| IFCT 2017 (Indian Food Composition Tables, ICMR-National Institute of Nutrition) | **UNCLEAR** (copyright ICMR-NIN; no open licence found) | Only food **codes and names** of matching IFCT rows are stored in `docs/food/ingredients_natural.json` and `app/assets/food/ingredients.json` (as references); **no IFCT nutrient values are bundled**. The `ifct_url` fields point to a CSV in the `@ifct2017/compositions` npm package, whose data licence was not checked. Before bundling any IFCT nutrient values, get permission or use an openly licensed source. |
| USDA FoodData Central (mentioned for future use) | Public domain (CC0) | Not used yet. |
| BIP-39 English word list (`app/assets/vault/bip39_english.txt`, 2048 words) | **UNCLEAR (low risk)**: taken from the Bitcoin BIP-39 specification (bitcoin/bips repository); the word list is reused by many MIT/BSD-licensed wallets, but no explicit licence statement for the list was recorded. | Keep unmodified (the app checks its SHA-256). Maintainers should record the source URL and licence. |
| Motivation messages (`app/assets/reminders/messages.json`, 208 messages) | Original text written for GymBuddy, plus 13 classic quotations | The 13 quotations (Marcus Aurelius, Seneca, Aristotle, Confucius, Lao Tzu, Emerson, Thoreau, Epictetus) cite translations published 1841-1917, which are public domain. **UNCLEAR (low risk):** the exact wording of each quotation against the cited translation has not been verified (Epictetus, Discourses I.15 is the least certain). |
| Ingredient, dish, menu-group and yoga-term lists (`app/assets/food/*.json`, `docs/food/*`, yoga dictionary) | Compiled for GymBuddy (names, Telugu transliterations, groups, short notes) | Some notes summarise facts found in public sources (IFCT, Wikipedia: CC BY-SA). Only short factual notes are kept, no copied text; **UNCLEAR (low risk)**: maintainers should confirm before release. |
| Product-label OCR fixtures (`app/test/fixtures/label_ocr/*.json`, `tools/label_bench/truth.json`, `results.json`) | Test data | OCR text read from photos of a few retail food packages (brand names, nutrition tables, manufacturer addresses, barcodes). Factual, test-only; brand names are trademarks of their owners. The photos themselves are not in git. |

## 8. Project assets and their origin

| Asset | Origin | Status |
|---|---|---|
| Yoga sounds `app/assets/sounds/yoga_drum.wav`, `yoga_bell.wav` | Generated by `scripts/make_yoga_sounds.py` (pure Python synthesis) | Project's own. |
| App icon and launcher icons (`assets/gymbuddy_*.png/.ico`, `app/assets/icon/*`, Android `mipmap-*`/`drawable-*`, `desktop/windows/runner/resources/app_icon.ico`) | Made for GymBuddy in October 2026 (purple-blue dumbbell); launcher sizes generated with `flutter_launcher_icons` | **UNCLEAR:** no source file or generator script is in the repository, so how the original image was made is not recorded. Maintainers should confirm it was created for the project (not taken from an icon site or a generator with restrictive terms) and, ideally, add the source file. |
| Google Play graphics (`docs/play-store/assets/icon-512.png`, `feature-graphic-1024x500.png`) | Generated by `docs/play-store/assets/make_graphics.py` from the app icon | Text is rendered with the Windows fonts Segoe UI / Arial (Microsoft). **UNCLEAR (low risk):** images of rendered text are normally fine, but re-rendering with an open font (for example Roboto or Noto Sans) removes the question. |
| Golden test images (`app/test/goldens/*.png`, `desktop/test/goldens/*.png`) | Screenshots rendered by the tests from fake data | Rendered with Roboto (Apache-2.0), the Material icon font (Apache-2.0) and, for Telugu text, the Windows font Nirmala UI (Microsoft). Same low-risk note as above. |
| Emoji in `app/assets/vault/objects.json` | Unicode characters (no images) | Drawn by the phone's own emoji font. |

## 9. Fonts

GymBuddy bundles **no font files**. The apps use the platform fonts (Roboto and Noto on Android, Segoe UI
on Windows) and the Material Icons font that Flutter bundles (Apache-2.0).
