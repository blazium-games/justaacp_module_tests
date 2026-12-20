# justaacp_module_tests

<p align="center"><img src=".github/readme/card.png" width="100%" alt="Agent Client Protocol module tests for Blazium Engine"></p>

**Agent Client Protocol:** An Agent Client Protocol client and dock inside the editor, so a coding agent can work in the open project.

Main classes: `JustAACPClient`, `JustAACPAgentDock`.

## Watch it run

<a href="https://github.com/blazium-games/blazium-assets/blob/main/Marketing/Videos/modules/module-justaacp-walkthrough.mp4"><img src=".github/readme/results.png" width="100%" alt="The Agent Client Protocol tests running on Blazium 0.9.83"></a>

Recorded on 2026-12-19 with the released Blazium 0.9.83 editor for Windows (Godot 4.8 line): **34 tests run, 164 checks passing, 2 failing.** [Watch the walkthrough](https://github.com/blazium-games/blazium-assets/blob/main/Marketing/Videos/modules/module-justaacp-walkthrough.mp4) (28 s). It shows the test files, the code of one test and the real run, with nothing typed by hand.

> **Known issue:** On Windows, 2 asserts fail with a `PeekNamedPipe` error in the pipe driver and the run then stops responding, so it needs a timeout. The other checks pass.

Run the same tests yourself from this folder. The [Blazium CLI](https://blazium.app/download/cli) downloads the exact editor version and gives you its path, so you test on the same build as the recording:

```bash
blazium-cli install 0.9.83
"$(blazium-cli editors path 0.9.83)" --headless --editor --path . -s run_tests.gd
```

In PowerShell:

```powershell
blazium-cli install 0.9.83
& (blazium-cli editors path 0.9.83) --headless --editor --path . -s run_tests.gd
```

To try another build, install it by version number (`blazium-cli install <version>`) and pass that number to `editors path`. `blazium-cli editors` lists what you have installed.

`--editor` is needed because the module registers editor-only classes.
