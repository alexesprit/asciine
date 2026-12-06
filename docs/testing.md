# Testing Asciine

Use full Xcode for Swift Testing and the native Metal compiler. The verified toolchain is Xcode 27.2 (27B52), Apple Swift 6.4.2, on Apple Silicon macOS 26.6.2. With Command Line Tools selected globally, select Xcode for the current shell:

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
```

The package uses Swift 5 language mode and targets macOS 14 for tests. The universal saver still targets macOS 13. SwiftPM uses its default sandbox and build driver. A restricted execution environment must allow SwiftPM's build and cache writes. Metal and packaged host checks additionally need access to the actual GPU and, for the host, a logged-in graphical session. Package tests can run with no shader compilation or saver build.

Keep the Aquarium release references in `Tests/visual/reference/` read-only. Only the project owner promotes a release reference after the core change merges. Use [the visual regression guide](visual-regression.md) to capture and compare isolated candidate runs.
