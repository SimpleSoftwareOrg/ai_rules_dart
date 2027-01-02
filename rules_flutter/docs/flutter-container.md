# Flutter apps from a container on a Mac

`flutter-container` runs Bazel in a Linux container on your Mac. From the same code it builds debug apps for the iOS
simulator, Android, macOS and the web, runs your tests, and starts the apps on the Mac. The project needs no change for it. Use it
to keep a build, or an agent that builds, away from the rest of the Mac.

The image holds neither Apple's software nor the Android SDK. The Mac's own are mounted into the container, which cannot
write to them.

| | iOS | macOS | Android | Web |
|---|---|---|---|---|
| Needs on the Mac | Xcode with an iOS simulator | Xcode | the Android SDK with the platform, the build tools and the NDK that the app names; to run it, an emulator or a phone | a browser |
| Builds | debug apps for the simulator (arm64), with plugins, pods, Swift and storyboards | debug apps (arm64) | debug APKs, with plugins in Kotlin, Java, C and C++ (CMake) | `flutter_web_app` |
| Needs `rules_flutter` | 1.19.0 | 1.19.0 | 1.20.0 | 1.19.0; 1.20.0 for integration tests |
| `run` starts it | in the simulator | as an app of the Mac, in the App Sandbox | on the device that `adb` sees, else on your first emulator | in the browser, at an address of this Mac |
| Does not build | apps for a device, release and profile apps | release and profile apps, a certificate's signature; extensions build, but `run` does not start them | release and profile apps | |

Also needed: a Mac with an Apple chip, and Docker Desktop, OrbStack or Colima. Tested with Xcode 27.3 and Colima; Docker
Desktop and OrbStack are not tested yet.

`flutter_test` and the other tests that run on Linux run in the container, and so do `flutter_integration_test` with
`platform = "web"` and `dart_web_test`, in the headless Chrome that the rules pin. Integration tests for iOS, Android and macOS
need a simulator, an emulator or a Mac, so they run on the Mac.

## Start

1. Give the container engine 6 GB of memory or more, and disk space for the image (about 5 GB) and each project (5 GB for one platform, 13 GB for all), and let it see Xcode, the Android SDK and your projects:

   - **Colima**: `colima start --vm-type vz --mount-type virtiofs --cpu 4 --memory 6 --mount /Applications/Xcode.app --mount "$HOME:w"`.
     A narrower folder than `$HOME` is better, if all your projects are in it. Then add the Android SDK:
     `--mount "$HOME/Library/Android/sdk"`.
   - **Docker Desktop**: Settings, Resources, File sharing: add `/Applications/Xcode.app`.
   - **OrbStack** shares the Mac's files as it is.

2. Get the launcher, one file, out of the image. Put it on your `PATH` and **not in the project** ([why](#what-it-isolates)):

   ```sh
   mkdir -p ~/.local/bin
   docker run --rm ghcr.io/simplesoftwareorg/rules-flutter-container:1.1.0 cat /opt/flutter_container/flutter-container > ~/.local/bin/flutter-container
   chmod +x ~/.local/bin/flutter-container
   ```

3. In the folder of your project's `MODULE.bazel`:

   ```sh
   flutter-container run //:app_ios       # build/flutter_container/<name>.app, started in the simulator
   flutter-container run //:app_macos     # build/flutter_container/<name>.app, started on the Mac
   flutter-container run //:app_android   # build/flutter_container/app_android/*.apk, started on the emulator or phone
   flutter-container run //:app_web       # build/flutter_container/app_web, opened in the browser
   flutter-container build //:app_ios     # only build it
   flutter-container test //...           # the tests, on Linux
   ```

The first build downloads Flutter and compiles everything, which takes minutes. The container stays up between commands,
so the next builds take seconds. `flutter-container stop` ends it; the downloads and build results stay, in a
volume of the container engine for each project. `flutter-container clean` deletes them.

`flutter-container bazel ...` runs any other Bazel command. Give it `--config=ios_container` for an iOS target
and `--config=macos_container` for a macOS target.
`flutter-container help` lists the commands and the environment variables, such as `FLUTTER_CONTAINER_DEVICE` for another simulator.

## Storyboards

Only Apple's `ibtool` compiles a storyboard, and it does not run on Linux. What `flutter create` writes
(`Main.storyboard`, `LaunchScreen.storyboard`, and `MainMenu.xib` of macOS) comes compiled with the image. When you have changed one, or a pod brings
one, the build stops and names it. Then, on the Mac:

```sh
flutter-container storyboards
```

It compiles what the build asked for with your Xcode, into `.flutter_container/storyboards`. Commit that folder and build
again. The results are found by the content of the storyboard, so a later change stops the build once more and never
gives an app with an old screen.

## What it isolates

The container runs as your user, without privileges, and sees these folders of the Mac: the project, and Xcode and the
Android SDK read-only. The launcher prints the project's folder when it starts a container. Each project has a cache of its own. It has network access, which Bazel needs for its downloads.

What it does not do:

- **The project is shared.** Whatever runs in the container can change it. So look at the changes before you run something
  of the project on the Mac itself: a script, a Git hook, Bazel, Xcode. This is why the launcher belongs outside the project.
- **A shared cache is shared trust.** With `FLUTTER_CONTAINER_CACHE` two projects can use one cache, and save the downloads. What runs
  in one can then read and change what Bazel runs for the other.
- **An app in the simulator is a program of your Mac.** The simulator is no sandbox: the app runs as your user, outside the
  container. `flutter-container run` starts one only when you call it.
- **An Android app runs in the emulator or on the phone,** which confines it as any other. It takes the place, and the data, of an
  app there that has the same application id and debug key. While `adb` runs on the Mac, programs that reach the Mac's local port 5037
  can use the phone, and some engines let a container reach it. So the launcher stops the server of `adb` if it has started it.
- **A web app runs in your browser,** which confines it as any other, and sends it the cookies that other servers at `127.0.0.1` have set.
- **A macOS app is a program of your Mac too. Run only one whose code you trust.** `flutter-container run` copies the app out of
  the project and signs it ad hoc with the App Sandbox, which keeps an app that makes a mistake away from your files. That is no
  wall against an app that was built to do harm, as the container is: look at the changes first, as for anything of the project
  that runs on the Mac. The app may use the network, this Mac's own servers included, and files that you pick. Its identifier
  begins with `flutter-container.`, so it does not share the data of the same app built elsewhere. Its extensions, helper apps
  and command line tools do not run here. The entitlements of the project are not used, so a feature that needs another one (the
  camera, say) fails until you build the app on the Mac. An app in `build/flutter_container` that you open by hand has no sandbox.
- **A tool that starts the launcher must set `PWD`** to its folder, as a shell does. The launcher compares the two to notice a
  folder that was replaced by a link. Start no container in a folder below a project whose container runs.

An agent can work in the container, in `flutter-container shell`. Install it in an image of your own:

```dockerfile
FROM ghcr.io/simplesoftwareorg/rules-flutter-container:1.1.0
USER root
RUN apt-get update && apt-get install -y nodejs npm   # what your agent needs
USER 1000:1000
```

```sh
docker build -t my-flutter-container . && FLUTTER_CONTAINER_IMAGE=my-flutter-container flutter-container shell
```

There it runs `container build //:app_ios` (or `app_macos`, `app_android`, `app_web`) and
`bazel test //...`. You look at the app with `flutter-container run` on the Mac.

## When something fails

**Xcode or the Android SDK "is empty here".** The engine's virtual machine does not see the folder: add it as in
[Start](#start), then `flutter-container stop`.

**Another Xcode or Android SDK is wanted.** The launcher takes `XCODE_APP`, else what `xcode-select` names, and `ANDROID_HOME`, else
`~/Library/Android/sdk`. Neither may be in the project, where the container could change them. When the build names missing Android
packages, install them on the Mac with `sdkmanager` or Android Studio.

**"aapt2 is a program for x86-64".** Google has the Android build tools for no other Linux. Docker Desktop, OrbStack and Colima
emulate x86-64 as they are; for Colima, `binfmt: true` in its configuration is the switch.

**The phone has the app with another signature** (`INSTALL_FAILED_UPDATE_INCOMPATIBLE`). Remove it with
`adb uninstall <application id>` once; that deletes its data.

**"no MODULE.bazel in ..." or "reached through a link".** The launcher mounts the folder it is called in and never looks for
another, as what runs in the container could lead it there.

**A module outside the workspace is not found.** Only the folder of `MODULE.bazel` is mounted. Set `FLUTTER_CONTAINER_ROOT` to
a folder that holds everything that a `local_path_override` or a path dependency names.

**The container stops or a compiler is killed.** That is mostly memory: give the engine more, or add `--jobs=2`.

**`mac_tool: ... is not answered in the container`.** The build called a command of Xcode that has no stand-in yet.
Please open an issue with that line.

## The image

`ghcr.io/simplesoftwareorg/rules-flutter-container` is built from
[`tools/flutter_container`](../tools/flutter_container) by a workflow of this repository, and a version is never replaced. Check
where one came from with:

```sh
gh attestation verify oci://ghcr.io/simplesoftwareorg/rules-flutter-container:1.1.0 --owner SimpleSoftwareOrg
```

To build it yourself: `docker build -t flutter-container:mine rules_flutter/tools/flutter_container`, then set
`FLUTTER_CONTAINER_IMAGE=flutter-container:mine`. It holds Swift, LLVM, [xtool](https://github.com/xtool-org/xtool) and Bazel.
`rules_apple` and `rules_swift` are the ones of your project; where they call a command of macOS, a program of the image
answers with an open tool. Apple's licence allows Xcode on Apple computers only, so the container refuses to work on any other.
