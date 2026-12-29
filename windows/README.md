# Open Council for Windows

The Windows preview runs the chat app in a native desktop window. Each member uses its own
command-line tool and provider login on this PC. You can start with one member.

![Dark Windows chat with eight fictional conversations and four members planning an observatory opening](../.github/assets/windows.png)

## Get started

1. [Download the Windows x64 installer](https://github.com/alisorcorp/opencouncil/releases/download/windows-v2.1.4-preview.1/OpenCouncil-Windows-2.1.4-x64-setup.exe)
   and run it. This unsigned 2.1.4 preview installs **Open Council** for the current Windows user
   and adds it to the Start menu. The [release notes](https://github.com/alisorcorp/opencouncil/releases/tag/windows-v2.1.4-preview.1)
   include the installer's SHA-256 checksum.
2. Install and sign in to the members you want to use. Run their setup commands in a Windows
   terminal under the same account that runs Council. The installer contains the app, font,
   artwork, and DeepSeek profile. Member tools are installed separately.
3. Open **Environment** with **Ctrl+,**. Choose **Check again** after installing a member.
   **Installed** means Council found the executable and any required local files. Each CLI
   handles authentication when it connects. Restart Council after changing your user PATH.
4. Press **Ctrl+N**, choose a project folder and members, and start a chat. A new chat waits
   for your first message. **Ctrl+Shift+N** opens a verdict, which starts when you submit
   the question. Conversations can use account quota or incur provider charges.

### Member setup

| Member | How to get connected |
| --- | --- |
| `@claude` | Install [Claude Code](https://code.claude.com/docs/en/quickstart) for Windows and run `claude auth login`. |
| `@codex` | Install the [Codex CLI](https://developers.openai.com/codex/cli/), run `codex`, sign in and complete [Windows sandbox setup](https://developers.openai.com/codex/windows/). Council checks the sandbox and model before sending a turn. |
| `@gemini` | Install [Antigravity CLI](https://antigravity.google/docs/getting-started/?tab=cli) and run `agy login`. Check `agy login --status`. Council verifies Google AI Pro and selects Gemini Neon with Extra High effort. |
| `@deepseek` | Install [DeepSeek Harness](https://github.com/deepseek-ai/deepseek-harness) and [pi-web-access](https://github.com/nicobailon/pi-web-access) with a compatible Node.js runtime. Configure your OpenRouter key and check your search provider as described below. |

For npm installations, use a Windows Node.js release supported by both packages. These are the
versions used for the Windows preview with Node.js 24.22.3.

```powershell
npm install --global @deepseek-ai/dsh@0.4.0-rc.2 pi-web-access@0.49.0
```

Set `OPENROUTER_API_KEY` in the harness credential store or the Windows user environment.
Keep keys out of project files and prompts. Council loads its own profile patch and checks
`openrouter` and `~deepseek/deepseek-flash-latest` before sending a prompt. It leaves the
harness's default profiles alone.

Council starts the search tool alongside DeepSeek. Search and fetching a known URL are
separate operations. Check that your network can reach the provider you choose. The
[search tool's configuration guide](https://github.com/nicobailon/pi-web-access#readme)
lists supported providers. Council uses `%USERPROFILE%\.dsh\web-search\web-search.json`
for this member, or the equivalent directory under `DSH_HOME` if set. For example, to use
Valyu, set `VALYU_API_KEY` in the private `.dsh\.env` file and put this in `web-search.json`.

```json
{
  "provider": "valyu",
  "valyuApiKey": "$VALYU_API_KEY"
}
```

### Using the app

- Address one member with `@`, ask everyone independently, then choose **Discuss**. Use
  **Where did we land?** or **Challenge the consensus** for a separate review.
- Click a member in the sidebar for activity, partial output, tool requests and approvals.
  **Stop** cancels active work. A muted member skips new turns.
- Use the timeline or **Ctrl+F** to jump to a message. Select a passage to quote or
  cross-check it. **What changed** compares a claim with the author's revision.
- Branch from a message to add members and keep the original intact. The branch starts fresh
  CLI sessions. Long histories are excerpted to fit the prompt.
- Save decisions by project folder and reopen them with **Ctrl+Shift+D**. Use **Ctrl+E**
  for a Markdown export or choose HTML from the chat menu.

Choose the project folder carefully. Ordinary members can edit files. With **one writer**
selected, Council requests restricted access for reviewers. Reviews, summaries and verdicts
use separate sessions and decline approval requests. The exact isolation depends on the CLI.
**Gemini YOLO** is off by default. Enabling it skips command and file approvals in ordinary
Gemini chats on this PC. It does not apply to reviewers or verdicts.

### Local history

Windows stores chats, drafts, decisions and preferences in
`%LOCALAPPDATA%\com.alisor.opencouncil\council.sqlite3`. Quit Council before copying the
database for backup. The file can contain project paths and private conversations. Each CLI
can also store its own sessions. The Windows library is separate from the Mac chat folders.
This preview does not import or sync Mac history. Member activity is a structured log in
the app. Use a Windows terminal for interactive CLI setup and login.

## Build from source

This is a Rust and Tauri app with a Vue and TypeScript interface running in WebView2.
Follow the [Windows prerequisites](https://v2.tauri.app/start/prerequisites/) for the
MSVC C++ build tools, Windows SDK, WebView2 and Rust stable. Install Node.js with npm.
Build from a full checkout so the asset script can read the shared artwork, fonts and
profile from the sibling `app` directory. The Windows build does not require Xcode.

```powershell
cd windows
npm ci
npm run desktop
```

To produce a per-user installer, quit the development app and run `npm run package`.
Look under `src-tauri\target\release\bundle\nsis\`. This command uses
`src-tauri/release.toml` to remove local source paths from the executable. Distribute
the setup executable alone. The build directory can contain local paths and debug files.
The first build downloads Rust dependencies and installer tools.

The preview was built on Windows 11 x64 with the MSVC toolchain, Rust 1.101.0 and
Node.js 24.9.0. The DeepSeek connection test used a separate Node.js runtime.

## Verify a build

Run these commands from `windows` on a signed-in Windows desktop.

```powershell
npm run build
npm test
cargo test --manifest-path src-tauri/Cargo.toml --release --locked
npm run test:windows
```

The desktop test builds a separate app identifier, starts local stand-ins, verifies every
member path, then exercises approvals, cancellation, persistence, long conversations,
branching, reviews, verdicts and appearance. It refuses to run with an existing test profile.
It writes screenshots to the ignored `test-results` folder and removes its disposable library
on exit. Run `npm run package` again before distributing an installer. The desktop test and
release build share the same executable output path.

The normal suites do not call paid models. The live Claude test is ignored by default and
requires a separate opt-in. On other hosts, run the following to exercise the storage and
protocol code without the desktop shell.

```sh
cargo test --manifest-path src-tauri/Cargo.toml --no-default-features --locked
```
