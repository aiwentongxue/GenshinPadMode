# OmniScale ANR

The six source files here are from [mfxswitch/omniscale](https://github.com/mfxswitch/omniscale/tree/c7c59cba9e4719bd22601ed878ebd643afd8042b/src),
commit c7c59cba9e4719bd22601ed878ebd643afd8042b. They are the five files
in src/anr and src/common/fsr4_fg_settings.h. Each identifies the MIT license
with SPDX. This integration uses the Metal host at a fixed multiplier of two.

The FG-V.B20 model, weights and converted Metal programs are external inputs
for local testing. They are not part of the distributed Framework or source
archive. Their provenance and permissions are separate from the MIT license
below. Use Scripts/prepare-anr.py to prepare a local copy or set GPM_ANR_MODEL
when building from source.

## MIT License

Copyright (c) 2026 pikandchute and OmniScale contributors

Permission is hereby granted, free of charge, to any person obtaining a copy
of this software and associated documentation files (the "Software"), to deal
in the Software without restriction, including without limitation the rights
to use, copy, modify, merge, publish, distribute, sublicense, and/or sell
copies of the Software, and to permit persons to whom the Software is
furnished to do so, subject to the following conditions:

The above copyright notice and this permission notice shall be included in all
copies or substantial portions of the Software.

THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR
IMPLIED, INCLUDING BUT NOT LIMITED TO THE WARRANTIES OF MERCHANTABILITY,
FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN NO EVENT SHALL THE
AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER
LIABILITY, WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM,
OUT OF OR IN CONNECTION WITH THE SOFTWARE OR THE USE OR OTHER DEALINGS IN THE
SOFTWARE.
