# Enpe Core ML packages (preview builds only)

Empty in the repository. `ios-testflight.yml` with `bundle_coreml: true` converts the pinned Enpe ONNX files
(`scripts/coreml/enpe_coreml.py`) and copies `encoder.mlpackage`, `decoder.mlpackage` and `vocos.mlpackage` here before the
build, so a TestFlight preview can measure CPU / GPU / Neural Engine on a real device. Store builds leave this folder empty
and use the ONNX/WebKit path; `EnpeCoreMLEngine.installedModelsDirectory()` finds the packages only when all three exist.
