# X-ray Lens

Android app for my Master's project, *CNN and Transformer Based Chest X-Ray Image Enhancement and
Classification* (IOE, Pulchowk Campus). Choose a chest X-ray (PNG, JPG or DICOM) and the app shows
it cleaned up by a U-Net, the findings flagged by a ResNet-50 + Vision Transformer classifier, and
where the model looked.

**Research demo only, not a medical device.**

The models run on the Hugging Face Space
[mukuldev99/xrayenhancement](https://huggingface.co/spaces/mukuldev99/xrayenhancement). The app
calls its `run` endpoint through Gradio's HTTP API, so it needs internet.

## Download

[Latest APK](https://github.com/mukuldev99/xray-app/releases/latest/download/xray-lens.apk)

## How it is built

Every push to `main` runs `.github/workflows/build.yml` on GitHub, which builds the APK and
publishes it as a release named after the `version` in `pubspec.yaml`. To release a new version,
raise `version` (for example `1.0.1+2`) and push.

Only the Flutter code (`lib/`), `pubspec.yaml`, the icon (`assets/`) and the workflow are kept in
the repository. The Android project files are created on GitHub by `flutter create`, then
`tool/patch_android.py` sets the app name and internet permission.

To work on it on your computer: install Flutter, then run

```
flutter create --platforms=android --org np.com.mukuldev --project-name xray_lens .
python tool/patch_android.py
flutter run
```

The APK is signed with a temporary key on each build, so to install a newer version, uninstall
the old one first.
