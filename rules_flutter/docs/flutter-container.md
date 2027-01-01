# iOS simulator apps from a container on a Mac

`flutter-container` runs Bazel in a Linux container on your Mac. It builds a debug app for the iOS simulator, runs your
tests, and starts the app in the simulator of the Mac. The project needs no change for it: the same `flutter_ios_app`
builds with Xcode on the Mac and here. Use it to keep a build, or an agent that builds, away from the rest of the Mac.

The image holds no Apple software. Your own Xcode is mounted into the container, which cannot write to it.

| | |
|---|---|
| Needs | a Mac with an Apple chip, Xcode with an iOS simulator, and Docker Desktop, OrbStack or Colima |
| Builds | debug apps for the simulator (arm64), with plugins, pods, Swift and storyboards |
| Tests | `flutter_test` and the other tests that run on Linux |
| Does not build | apps for a device, release and profile apps, macOS apps: use Xcode on the Mac |
| Tested with | `rules_flutter` 1.19.0, Xcode 27.3, Colima. Docker Desktop and OrbStack are not tested yet |

## Start

1. Give the container engine 6 GB of memory or more, and disk space for the image (about 5 GB) and each project (4 GB or more), and let it see Xcode and your projects:

   - **Colima**: `colima start --vm-type vz --mount-type virtiofs --cpu 4 --memory 6 --mount /Applications/Xcode.app --mount "$HOME:w"`.
     A narrower folder than `$HOME` is better, if all your projects are in it.
   - **Docker Desktop**: Settings, Resources, File sharing: add `/Applications/Xcode.app`.
   - **OrbStack** shares the Mac's files as it is.

2. Get the launcher, one file, out of the image. Put it on your `PATH` and **not in the project** ([why](#what-it-isolates)):

   ```sh
   mkdir -p ~/.local/bin
   docker run --rm ghcr.io/simplesoftwareorg/rules-flutter-container:1.0.0 cat /opt/flutter_container/flutter-container > ~/.local/bin/flutter-container
   chmod +x ~/.local/bin/flutter-container
   ```

3. In the folder of your project's `MODULE.bazel`:

   ```sh
   flutter-container build //:app_ios   # build/flutter_container/<name>.app
   flutter-container run //:app_ios     # the same, then start it in the simulator
   flutter-container test //...         # the tests, on Linux
   ```

The first build downloads Flutter and compiles everything, which takes minutes. The container stays up between commands,
so the next builds take seconds. `flutter-container stop` ends it; the downloads and build results stay, in a
volume of the container engine for each project. `flutter-container clean` deletes them.

`flutter-container bazel ...` runs any other Bazel command. Give it `--config=ios_container` for an iOS target.
`flutter-container help` lists the commands and the environment variables, such as `FLUTTER_CONTAINER_DEVICE` for another simulator.

## Storyboards

Only Apple's `ibtool` compiles a storyboard, and it does not run on Linux. The two that `flutter create` writes
(`Main.storyboard` and `LaunchScreen.storyboard`) come compiled with the image. When you have changed one, or a pod brings
one, the build stops and names it. Then, on the Mac:

```sh
flutter-container storyboards
```

It compiles what the build asked for with your Xcode, into `.flutter_container/storyboards`. Commit that folder and build
again. The results are found by the content of the storyboard, so a later change stops the build once more and never
gives an app with an old screen.

## What it isolates

The container runs as your user, without privileges, and sees two folders of the Mac: the project, and Xcode
read-only. Each project has a cache of its own. It has network access, which Bazel needs for its downloads.

What it does not do:

- **The project is shared.** Whatever runs in the container can change it. So look at the changes before you run something
  of the project on the Mac itself: a script, a Git hook, Bazel, Xcode. This is why the launcher belongs outside the project.
- **A shared cache is shared trust.** With `FLUTTER_CONTAINER_CACHE` two projects can use one cache, and save the downloads. What runs
  in one can then read and change what Bazel runs for the other.
- **An app in the simulator is a program of your Mac.** The simulator is no sandbox: the app runs as your user, outside the
  container. `flutter-container run` starts one only when you call it.

An agent can work in the container, in `flutter-container shell`. Install it in an image of your own:

```dockerfile
FROM ghcr.io/simplesoftwareorg/rules-flutter-container:1.0.0
USER root
RUN apt-get update && apt-get install -y nodejs npm   # what your agent needs
USER 1000:1000
```

```sh
docker build -t my-flutter-container . && FLUTTER_CONTAINER_IMAGE=my-flutter-container flutter-container shell
```

There it runs `container build //:app_ios` and `bazel test //...`. You look at the app with `flutter-container run //:app_ios`
on the Mac.

## When something fails

**Xcode is not found** ("no Xcode with the iOS simulator's SDK at /opt/Xcode.app"). The engine's virtual machine does not
see the folder: add it as in [Start](#start), then `flutter-container stop`. With more than one Xcode, set `XCODE_APP` or
`xcode-select`.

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
gh attestation verify oci://ghcr.io/simplesoftwareorg/rules-flutter-container:1.0.0 --owner SimpleSoftwareOrg
```

To build it yourself: `docker build -t flutter-container:mine rules_flutter/tools/flutter_container`, then set
`FLUTTER_CONTAINER_IMAGE=flutter-container:mine`. It holds Swift, LLVM, [xtool](https://github.com/xtool-org/xtool) and Bazel.
`rules_apple` and `rules_swift` are the ones of your project; where they call a command of macOS, a program of the image
answers with an open tool. Apple's licence allows Xcode on Apple computers only, so the container refuses to work on any other.
