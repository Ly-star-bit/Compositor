# Licensing

Compositor's own source code is under the MIT License, © 2026 Wonder Assembly LLC: see [LICENSE](LICENSE). That hasn't changed.

The film simulation links an engine under the GNU General Public License. **A build of Compositor that includes it, such as a release of this repository that has Film Simulation, is distributed as a whole under [GPL-3.0-or-later](LICENSE-GPL-3.0.txt)**, without warranty. Whoever passes such a build on has to offer its source code under the same license. Compositor's own files can still be taken and used on their own under MIT.

| What | Where | License |
| --- | --- | --- |
| Compositor | everything not listed below | MIT ([LICENSE](LICENSE)) |
| Film simulation engine, derived from spektrafilm by Andrea Volpato | `Compositor/ThirdParty/SpektraEngine/` (except `metal-cpp/`), `Compositor/Resources/SpektraData.bundle/shaders/` | GPL-3.0-or-later |
| spektrafilm's film and paper profiles, and the print LUTs and minilab tables made from them | `Compositor/Resources/SpektraData.bundle/` | CC BY-SA 4.0 ([SPEKTRAFILM_LICENSE.txt](Compositor/Resources/SpektraData.bundle/SPEKTRAFILM_LICENSE.txt)) |
| The other data in the same bundle | `Compositor/Resources/SpektraData.bundle/` | several sources, one by one in the notices below |
| Lens and camera measurements of the [Lensfun](https://github.com/lensfun/lensfun) project, converted to another format by [scripts/make-lens-profiles.py](scripts/make-lens-profiles.py) | `Compositor/Resources/LensProfiles.bin` | CC BY-SA 3.0 ([text](https://creativecommons.org/licenses/by-sa/3.0/legalcode)) |
| metal-cpp | `Compositor/ThirdParty/SpektraEngine/metal-cpp/` | Apache-2.0 ([text](Compositor/ThirdParty/SpektraEngine/metal-cpp/metal-cpp-LICENSE.txt)) |
| libwebp | `Compositor/ThirdParty/libwebp/` | BSD-3-Clause ([text](Compositor/ThirdParty/libwebp/libwebp-COPYING.txt), [patents](Compositor/ThirdParty/libwebp/libwebp-PATENTS.txt)) |
| Sparkle | fetched by Swift Package Manager | MIT, with the licenses of the code it includes |

These models are in neither this repository nor the app. The app downloads them to the person's own Mac, from where they are published:

| Model | When | License |
| --- | --- | --- |
| DepthMini, distilled from [Depth Anything V2 Small](https://github.com/DepthAnything/Depth-Anything-V2), its first weights torchvision's MobileNetV3 | the first time a filter needs a photo's depth | Apache-2.0, and BSD-3-Clause for torchvision's |
| MoGe-2 by Microsoft, [as a Core ML model](https://github.com/john-rocky/CoreML-Models) | the first time Detailed Shape is turned on in Lighting Effects | MIT |
| MediaPipe Selfie Multiclass by Google, [as a Core ML model](https://github.com/kpgalligan/doctored-models) | only with the Download button in Settings › AI | Apache-2.0 |

The full attributions, including what could not be established about some of the film data, are in [ThirdPartyNotices.txt](Compositor/Resources/ThirdPartyNotices.txt). It is copied into the app with the license texts, and the About panel credits the same sources.

Film, paper and camera names are their owners' trademarks. Compositor is not affiliated with or endorsed by them, or by the spektrafilm or SpektraLab projects.
