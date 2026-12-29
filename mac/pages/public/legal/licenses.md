# Open-source licenses

The stream window is a fork of Moonlight-qt 6.1.0 and is licensed under
GPL-3.0. The full license is inside the app, in Contents/Resources/Licenses.
The source code is at https://github.com/SKgiet2021/antcloud-launcher.

The stream window contains:

- Qt 6 (LGPL-3.0, dynamically linked)
- FFmpeg 7.0 (LGPL-2.1-or-later, dynamically linked)
- SDL 2 and SDL2_ttf (Zlib), with FreeType (FreeType License) and HarfBuzz (MIT)
- OpenSSL 3 and 4 (Apache-2.0)
- Opus (BSD-3-Clause)
- discord-rpc, qmdnsengine and h264bitstream (MIT, MIT and LGPL-2.1)
- SDL_GameControllerDB (Zlib)
- Libraries Qt needs: ICU (Unicode License), GLib and libintl (LGPL-2.1-or-later),
  PCRE2 (BSD-3-Clause), D-Bus (AFL-2.1 or GPL-2.0-or-later), Zstandard
  (BSD-3-Clause), Brotli (MIT), libpng and libjpeg-turbo (libpng and BSD-style),
  md4c (MIT), double-conversion (BSD-3-Clause), BLAKE2 (CC0) and Graphite2
  (LGPL-2.1-or-later)

The app's engine uses .NET 10 (MIT) and SocketIOClient (MIT).

The private link to the cloud PC, `antcloud-link`, is built with Tailscale's
tsnet (BSD-3-Clause) and other permissively licensed Go modules.

The list of known AI models that Vega carries, with what each model can take
and give (text, pictures, sound, video and PDF files), is written from the
open list at https://models.dev (https://github.com/sst/models.dev). Models.dev
is under the MIT licence, Copyright (c) 2025 models.dev. The built copy is
`ModelCatalogue.swift` in `app/Sources/VegaKit`, made by
`mac/app/scripts/model-catalogue.py`.

This build is not affiliated with or endorsed by the vendor. Antcloud and
Moonlight names and marks belong to their respective owners.
