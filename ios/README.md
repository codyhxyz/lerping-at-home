# The iPad and iPhone app

The same engine (`Sources/LerpCore`) as the Mac's screensaver, with an app around it (`Sources/iOS`). iOS has no place for a third-party screensaver, so this is one you open. It needs iOS 26.

- **Drag** turns a scene that has a camera. On any other look it moves the first two settings its shader declares.
- **Pinch** zooms, **double-tap** resets, **tap** shows or hides the bar.
- Looks that draw the screen as a window follow the tilt of the device.
- On an iPad's keyboard, the arrows step through the screensavers and space pauses.

## Build

```sh
make ios
```

collects what the app ships into `build/ios/Resources`, bakes the library's pictures and writes `ios/Lerping.xcodeproj` from `ios/project.yml` (with [XcodeGen](https://github.com/yonaskolb/XcodeGen)). Commit the project: Xcode Cloud opens it. Run it again after adding a file or changing a shader.

`scripts/ios-assets.py` decides what ships: what `Packaging/release-allowlist.json` lets a release carry, less Minecraft, the critter, and any capture over 1.5 million splats. A capture ships whole or not at all.

## Test

```sh
xcodebuild -project ios/Lerping.xcodeproj -scheme Lerping -destination 'platform=iOS Simulator,name=iPad Pro 11-inch (M5)' test
```

- `LooksTests` draws every screensaver and compares it with the picture the Mac baked.
- `HandsTests` turns, zooms, tunes, searches, shuffles and shares. `TEST_RUNNER_SHOTS=/some/folder` keeps a picture of each step.

The simulator has no Metal 4, no EDR and no gyroscope, so `neural-field`, `neural-ca`, brightness past white and tilt need a real device.

## Release

Xcode Cloud builds releases. It has no captures and no GPU for the pictures, so they are packed here first:

```sh
make ios ios-pack REMOTE=1
```

uploads one archive and pins its hash in `ios/resources.sha256`, which `ci_scripts/ci_post_clone.sh` fetches and checks. The build stops if a shader in git differs from the one in the archive.

Commit the hash and push. Then build `main` and send it to TestFlight:

```sh
asc xcode-cloud run --app com.hergenroeder.lerping.ios --workflow "Internal TestFlight Build" --branch main --wait
```

TestFlight does not hand a build from Xcode Cloud to the Internal group by itself, whatever the group's settings say. Once it has processed:

```sh
asc builds add-groups --app com.hergenroeder.lerping.ios --latest --group Internal
```

Nothing builds on a push: the project's other workflow, Default, is turned off.
