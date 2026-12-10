# TG-Archive-iOS: agent notes

TG Archive is the read-only iPhone and iPad client for a self-hosted
[Telegram-Archive](https://github.com/GeiserX/Telegram-Archive) server. SwiftUI, Swift 6, iOS 18, no
third-party packages. The one design the code follows is [docs/DESIGN.md](docs/DESIGN.md); read it
before changing anything.

## Layout

- `project.yml`: the XcodeGen spec and the single source of truth. The `.xcodeproj` is generated and
  never committed.
- `TGArchive/`: the app. `TGArchiveTests/`: unit tests (Swift Testing) with JSON fixtures captured from
  the demo server. `TGArchiveUITests/`: UI tests (XCTest) that run against the demo server.
- `scripts/`: the simulator picker, the Required Reason API check, the demo server and the fixture capture.

## Build and test

Builds, tests, simulators and the demo server run on a Mac with Xcode, never on the laptop you edit on.

```bash
brew install xcodegen
xcodegen generate                                  # writes TGArchive.xcodeproj from project.yml
xcodebuild test -project TGArchive.xcodeproj -scheme TGArchive \
  -destination "platform=iOS Simulator,id=$(scripts/pick-simulator.sh)" \
  -skip-testing:TGArchiveUITests/SplitLayoutTests \
  -parallel-testing-enabled NO                     # SplitLayoutTests run only on an iPad: MINI_DEVICE=ipad-11
scripts/check-required-reason-apis.sh --self-test && scripts/check-required-reason-apis.sh
```

- From an editing laptop, run `scripts/mini-test.sh`. It copies the checkout over ssh to the Mac named by
  `MINI_HOST`, generates the project, runs the unit and UI tests on a simulator and applies the same
  test-count gate as CI. The script's header lists its other settings.
- `scripts/demo-server.sh start|stop|status|reset` runs a demo Telegram-Archive viewer on
  `127.0.0.1:8000` with invented data, for the UI tests and the store screenshots
  ([docs/DESIGN.md](docs/DESIGN.md) section 5). `scripts/capture-fixtures.sh` refreshes the unit-test
  fixtures from a running demo. `scripts/build-demo-archive.sh [media-dir]` turns the fixtures (and the
  demo server's photos) into the archive bundled for "Try the Demo"; rerun it after a fixture capture.
- CI (`.github/workflows/ci.yml`) runs the unit and UI tests, a test-count gate, the Required Reason API
  check and a Release build. When you add tests, raise the count in the gate.
- CI runs the iPhone and iPad passes as two jobs. The required "Build and test" check passes only when
  both pass, and "Re-run failed jobs" reruns only the failed pass.
- A UI test that fails in CI gets exactly one retry. A test that fails twice fails the job.
  `scripts/gate-test-results.sh` lists every retried test in the job summary and as a warning, so read
  them. Unit tests get no retry. A red run after the retry is a real failure: investigate it, never
  rerun it away. Only a runner failure, such as "lost communication with the server", may be rerun.

## How changes land

- Every change lands through a pull request, and only once the required "Build and test" check is
  green. `main` takes no direct pushes. Pull requests are never drafts.
- Conventional commits. Actions are pinned to a commit SHA.
- A gate you add must be able to fail: show it red once, with a broken input or a negative control.

## File ownership

Implementation runs in stages, listed in [docs/DESIGN.md](docs/DESIGN.md) section 8, and each stage owns
its files. Stages that run at the same time never touch the same file. A stage edits another stage's file
only where section 8 says so. When a fact in the design turns out wrong, the stage fixes it with a
one-line note in that document.

## Naming and disclosure

- The app is "TG Archive" everywhere: display name, store name, About screen. "Telegram" is never part
  of the app name, subtitle, keywords, bundle id or icon.
- The icon is the Telegram-Archive mark, the same as the server project's: an open ring that runs back
  around two message rows, in our teal. No paper plane. Never Telegram's own logo,
  in the icon or anywhere else.
- The store description and the About screen carry the disclosure from
  [docs/DESIGN.md](docs/DESIGN.md) section 1, word for word. Never call the app "unofficial": it is the
  official iOS client of the Telegram-Archive project. What it is not is a Telegram product.
- Nothing in this repository names a private server, hostname, person or deployment: not in code, docs,
  fixtures, commit messages or pull requests. Write "your server" or "the demo server". Review
  credentials and the public demo address live only in App Store Connect.

## License

GPL-3.0-or-later with the App Store distribution permission in `NOTICE`.
