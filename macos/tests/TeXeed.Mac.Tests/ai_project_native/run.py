"""Run the WPF-matched notes.md flow and native live editor/copy/save regression."""
import argparse
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from ai_project_bridge import Plan, bridge_command, bundled_bridge, created, mock_call, output_values, tex, repository, server_for


from native_ci import compile_flags


class NotesPlan:
    def __init__(self, mode, old, new):
        self.mode = mode
        self.old = old
        self.new = new
        self.step = 0

    def response(self, payload):
        step = self.step
        self.step += 1
        functions = next(item["tools"] for item in payload["tools"] if item["name"] == "project")
        names = {item["name"] for item in functions}
        # PowerShell is optional on Mac. Even when installed, the read-only
        # connection must neither offer the tool nor advertise it to the model.
        assert ("shell" in names) == ("macOS PowerShell" in payload["instructions"])
        if self.mode == "readOnly":
            assert "shell" not in names
        assert ("replace_source" in names) == (self.mode != "readOnly"), names
        result = output_values(payload)
        if step == 0:
            return [
                mock_call("read", "read_source", dict(file="notes.md", start_line=1, line_count=10)),
                mock_call("outside", "read_source", dict(file="../outside.md", start_line=1, line_count=10)),
            ]
        if step == 1:
            assert self.old in result["read"] and "相对源码路径" in result["outside"], result
            fingerprint = re.search(r"SHA256=([A-F0-9]+)", result["read"])[1]
            return [
                mock_call("edit", "replace_source", dict(file="notes.md", expected_sha256=fingerprint, old_text=self.old, new_text=self.new)),
                mock_call("outsideEdit", "replace_source", dict(file="../outside.md", expected_sha256=fingerprint, old_text="Sentinel.", new_text="Illegal.")),
            ]
        if step == 2:
            if self.mode == "readOnly":
                assert "权限" in result["edit"] and "权限" in result["outsideEdit"], result
            else:
                assert "已修改 notes.md" in result["edit"] and "相对源码路径" in result["outsideEdit"], result
                return [mock_call("save", "save_project", {})]
        elif step == 3:
            assert "已保存" in result["save"], result
        return [dict(type="message", role="assistant", content=[dict(type="output_text", text=f"Windows fixture {self.mode} completed")])]


def build_probe(sandbox):
    mac = repository / "src/TeXeed.Mac/Sources/TeXeedMac"
    delegate = (mac / "AppDelegate.swift").read_text()
    start = delegate.index("@main struct TeXeedMain")
    end = delegate.index("@MainActor final class AppDelegate", start)
    adapted = sandbox / "AppDelegate.swift"
    # The original delegate configures and connects the actual workspace. The
    # probe supplies its own entrypoint so the project can be opened off-screen.
    adapted.write_text(delegate[:start] + delegate[end:] + """
extension AppDelegate {
    func seedWorkspace(_ path: String) {
        configureWindow()
        connect()
        state.livePreview = false
        state.open(path)
    }

    func openChat(_ id: String? = nil) {
        if let id { openAIConversation(id, destination: .base(.left)) }
        else { aiConversation() }
    }
    func closeFixtureProject() { closeWorkspace() }
    var fixtureChatPane: AIWorkspaceView? {
        guard let key = focusedBaseTab, let id = Self.conversationID(for: key),
              let tab = conversationTabs[id], tab.controller.hasLoadedConversation,
              tab.view.window === window else { return nil }
        return tab.view
    }
    var fixtureWindow: NSWindow { window }
    var fixtureWorkspace: WorkspaceView { workspace }
    var fixtureState: Workspace { state }
}
""")
    files = [path for path in sorted(mac.glob("*.swift")) if path.name != adapted.name]
    preview = sandbox / "PDFPreview.swift"
    preview.write_text((mac / preview.name).read_text() + """
extension PDFPreview {
    static func fixtureQuote(_ pdf: String) throws -> AIAnnotationInput {
        let bytes = try Data(contentsOf: URL(fileURLWithPath: pdf))
        let page = PDFDocument(data: bytes)!.page(at: 0)!
        let rect = page.selection(for: NSRange(location: 0, length: 2))!.bounds(for: page)
        let batch = try PDFAnnotationRender.capture(data: bytes, regions: [.init(page: 1, rect: rect)])
        return .init(kind: "pdf", pdfBlocks: batch.regions.map { image in
            AIPDFQuote(page: image.page, x: image.rect.minX, y: image.rect.minY,
                       width: image.rect.width, height: image.rect.height, imageBase64: image.data.base64EncodedString())
        }, pdfRevision: batch.revision, pdfPath: pdf)
    }
}
""")
    files = [p for p in files if p.name != preview.name] + [preview, adapted, Path(__file__).with_name("Probe.swift")]
    binary = sandbox / "TeXeedProjectToolProbe"
    subprocess.run(["swiftc", "-swift-version", "5", "-parse-as-library", *compile_flags(files, sandbox),
                    *map(str, files), "-o", str(binary)], check=True)
    return binary


def configure(bridge, env, port):
    profile = dict(id="fixture", name="Local project fixture", baseUrl=f"http://127.0.0.1:{port}/v1",
                   model="mock", reasoningEffort="", kind="responses")
    setup = subprocess.run(bridge, input=json.dumps(dict(command="aiConfigure", aiProfile=profile, activateProfile=True)),
                           env=env, text=True, capture_output=True, timeout=10, check=True)
    assert json.loads(setup.stdout)["ok"], setup.stdout


def probe(binary, env, *arguments):
    result = subprocess.run([str(binary), *map(str, arguments)], env=env, text=True, capture_output=True, timeout=100)
    print(result.stdout, end="")
    if result.stderr:
        print(result.stderr, end="", file=sys.stderr)
    assert result.returncode == 0, result.returncode


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("bridge", nargs="?", type=Path, default=bundled_bridge, help="compiled executable bridge")
    parser.add_argument("--pdf", action="store_true", help="Compile a Chinese PDF and send a PDF quotation via Cmd+Enter")
    args = parser.parse_args()
    bridge_path = args.bridge.resolve()
    if not os.access(bridge_path, os.X_OK):
        parser.error("the AppKit probe requires an executable native bridge")
    bridge = bridge_command(bridge_path)
    with tempfile.TemporaryDirectory(prefix="texeed-native-project-") as temporary:
        sandbox = Path(temporary).resolve()
        binary = build_probe(sandbox)

        root, home, outside = sandbox / "tex", sandbox / "data", sandbox / "outside"
        root.mkdir()
        outside.mkdir()
        main_path = root / "main.tex"
        raw = tex.replace("{article}", "[UTF8,fontset=fandol]{ctexart}") if args.pdf else tex
        main_path.write_bytes(b"\xef\xbb\xbf" + raw.encode())
        (outside / "sentinel.tex").write_text("外部文件")
        (root / "linked").symlink_to(outside, target_is_directory=True)
        preferences = sandbox / "preferences"
        preferences.mkdir()
        env = dict(os.environ, TEXEED_HOME=str(home), TEXEED_MAC_BRIDGE=str(bridge_path), CFFIXED_USER_HOME=str(preferences))
        plan = Plan("full")
        with server_for(plan) as port:
            configure(bridge, env, port)
            if args.pdf:
                env["TEXEED_FIXTURE_PDF"] = "1"
            probe(binary, env, main_path)
        if args.pdf:
            payload = json.dumps(plan.payloads[0]["input"], ensure_ascii=False)
            assert "校对这个位置" in payload and "input_image" in payload, str(payload[:600])
            probe(binary, env, main_path, "reopened")
        assert (outside / "sentinel.tex").read_text() == "外部文件" and not (outside / "evil.tex").exists()
        assert (root / "chapters/new.tex").read_bytes() == created.encode("utf-8")

        notes_root = sandbox / "notes"
        notes_root.mkdir()
        notes = notes_root / "notes.md"
        sentinel = sandbox / "outside.md"
        notes.write_bytes(b"Original note.\n")
        sentinel.write_bytes(b"Sentinel.\n")
        for mode, old, new in [
            ("fullAccess", "Original note.", "Full edit."),
            ("askBeforeShell", "Full edit.", "Ask-mode edit."),
            ("readOnly", "Ask-mode edit.", "Read-only forbidden."),
        ]:
            with server_for(NotesPlan(mode, old, new)) as port:
                configure(bridge, env, port)
                expected = old if mode == "readOnly" else new
                probe(binary, env, notes, f"Read notes.md. Replace {old} with {new} and save.", expected, mode)
                assert notes.read_text().strip() == expected and sentinel.read_bytes() == b"Sentinel.\n"
        print("PASS identical Windows notes.md sequence with fresh Mac windows and project boundary checks")


if __name__ == "__main__":
    main()
