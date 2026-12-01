"""Build a portable, offline preview from the app's shipped WebView sources."""
import argparse
import base64
import mimetypes
import re
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1] / "assets/magical_conch"


def data_url(path, mime=None):
    encoded = base64.b64encode(path.read_bytes()).decode("ascii")
    return "data:" + (mime or mimetypes.guess_type(path)[0]) + ";base64," + encoded


def inline_js(source, module=False):
    kind = ' type="module"' if module else ""
    return "<script" + kind + ">" + source.replace("</script", r"<\/script") + "</script>"


# This storage belongs to the preview tab only. Resetting a wish leaves reply IDs intact.
STORAGE = """
const previewValues = new Map([["conch:ui", "willow"]]);
Object.defineProperty(window, "localStorage", {value: {
  getItem: key => previewValues.get(key) ?? null,
  setItem: (key, value) => previewValues.set(key, String(value)),
  removeItem: key => previewValues.delete(key)
}});
"""

BAR = """
<aside id="preview-bar" aria-label="반복 검증">
  <strong>소원 검증 · 횟수 제한 없음</strong>
  <select id="examples" aria-label="소원 예시">
    <option value="">예시 선택</option>
    <option>월급을 두 배로 올려줘</option>
    <option>퇴근하고 치킨 먹고 싶어</option>
    <option>오후 3시에 퇴근하고 싶어</option>
    <option>10분만 더 자고 싶어</option>
    <option>오로라를 보고 싶어</option>
    <option>시간을 되돌려 줘</option>
  </select>
  <button id="try-wish">소원 빌기</button>
  <button id="new-wish">새 소원 입력</button>
</aside>
"""
STYLE = """
#preview-bar{display:flex;align-items:center;justify-content:center;flex-wrap:wrap;gap:.5rem;padding:.5rem;background:#18261c;color:#eee;font:14px/1.4 system-ui,sans-serif}
#preview-bar button,#preview-bar select{font:inherit;color:inherit;background:#24392b;border:1px solid #91a98a;border-radius:.5rem;padding:.35rem .65rem}
#preview-bar #try-wish{background:#dcecbf;color:#142617;font-weight:bold}
#preview-bar :disabled{opacity:.5}
.switcher{display:none}
body{--bar-height:52px}
.shell,.shell-main>.app{min-height:calc(100dvh - var(--bar-height))}
@media(max-width:640px){.shell{height:calc(100dvh - var(--bar-height))}}
"""

PREVIEW = """
{
  const app = window.__conch;
  const entry = () => document.querySelector('#app input:not([type="hidden"])');
  const submit = document.querySelector('#try-wish');
  const fresh = document.querySelector('#new-wish');
  const examples = document.querySelector('#examples');
  function fill(text) {
    entry().value = text;
    entry().dispatchEvent(new Event('input', {bubbles:true}));
  }
  function edit(text) {
    app.devReset();
    fill(text);
    entry().focus();
  }
  function sync() {
    const phase = app.snapshot.phase;
    const busy = phase === 'resolving' || phase === 'dragging';
    submit.disabled = busy;
    fresh.disabled = busy;
    examples.disabled = busy;
    submit.textContent = phase === 'result' ? '같은 소원 다시 빌기' : '소원 빌기';
  }
  new ResizeObserver(() => document.body.style.setProperty('--bar-height',
    document.querySelector('#preview-bar').offsetHeight + 'px')).observe(document.querySelector('#preview-bar'));
  new MutationObserver(sync).observe(document.querySelector('#app'), {
    subtree:true, childList:true, attributes:true, attributeFilter:['data-phase']
  });
  submit.onclick = () => {
    if (app.snapshot.phase === 'result') edit(app.snapshot.question);
    if (!entry().value.trim()) { entry().focus(); return; }
    document.querySelector('.willow.ring').dispatchEvent(new KeyboardEvent('keydown', {key:'Enter', bubbles:true}));
  };
  fresh.onclick = () => { examples.value=''; edit(''); };
  examples.onchange = () => { if (examples.value) edit(examples.value); };
  fill(examples.options[1].value);
  window.__memeConchAudio.setForeground(true);
  sync();
}
"""


def build():
    html = (ROOT / "index.html").read_text(encoding="utf8")
    def scripts(match):
        attrs, path = match.groups()
        source = (ROOT / path).read_text(encoding="utf8")
        if 'type="module"' not in attrs:
            wav = "assets/audio/willow-jingle.wav"
            return inline_js(STORAGE) + inline_js(source.replace("/" + wav, data_url(ROOT / wav, "audio/wav")))
        def module_url(dep):
            return 'from "' + data_url((ROOT/path).parent / dep[1], "text/javascript") + '"'
        source = re.sub(r'from "(\./[\w-]+\.js)"', module_url, source)
        for image in (ROOT / "assets/conch").glob("*.png"):
            source = source.replace(image.relative_to(ROOT).as_posix(), data_url(image))
        return inline_js(source + "\n" + PREVIEW, module=True)
    html = re.sub(r'<script ([^>]*?)src="/([^"?]+)(?:\?[^"]*)?"></script>', scripts, html)
    def css(match):
        return "<style>" + (ROOT / match[1]).read_text(encoding="utf8") + STYLE + "</style>"
    html = re.sub(r'<link rel="stylesheet"[^>]*href="/([^"]+)"[^>]*>', css, html)
    return html.replace('<div id="app">', BAR + '<div id="app">')


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("output", type=Path)
    output = parser.parse_args().output
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_text(build(), encoding="utf8")
