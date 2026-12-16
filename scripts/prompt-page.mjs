import { readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import assert from 'node:assert/strict'

process.chdir(fileURLToPath(new URL('..', import.meta.url)))
const source = readFileSync('BUILD_PROMPT.md', 'utf8')
const phases = source.split(/^## \d+\. /m)
const intro = phases.shift().split('\n\n').slice(1).join('\n\n')
const names = ['Project boundaries','Native Mac app','Skydive controls','Ten MCP tools','Ownership & recovery','Task monitoring','Mac permissions','Client setup','Tests & delivery']
assert.equal(phases.length, names.length)
const escape = s => s.replaceAll('&', '&amp;').replaceAll('<', '&lt;').replaceAll('>', '&gt;')
const inline = s => escape(s).replace(/\x60([^\x60]+)\x60/g, '<code>$1</code>').replace(/\*\*(.+?)\*\*/g, '<strong>$1</strong>')
function blocks(s) {
  return s.trim().split(/\n\n+/).map(block => {
    const lines = block.split('\n')
    if (block.startsWith('\x60\x60\x60')) return '<pre>' + escape(lines.slice(1,-1).join('\n')) + '</pre>'
    if (block.startsWith('| ')) return '<dl>' + lines.slice(2).map(row => {
      const [,tool,description] = row.split('|')
      return '<dt>' + inline(tool.trim()) + '</dt><dd>' + inline(description.trim()) + '</dd>'
    }).join('') + '</dl>'
    if (/^(-|\d+\.) /.test(block)) {
      const tag = block.startsWith('-') ? 'ul' : 'ol'
      return '<' + tag + '>' + lines.map(l => '<li>' + inline(l.replace(/^(-|\d+\.) /,'')) + '</li>').join('') + '</' + tag + '>'
    }
    return '<p>' + inline(block) + '</p>'
  }).join('\n')
}
const number = i => String(i + 1).padStart(2,'0')
const links = names.map((name,i) => '<a href="#p' + i + '"><b>' + number(i) + '</b>' + escape(name) + '</a>').join('')
const body = phases.map((phase,i) => {
  const [title, ...lines] = phase.split('\n')
  return '<section id="p' + i + '"><small>PHASE ' + number(i) + '</small><h2>' + escape(title) + '</h2>' + blocks(lines.join('\n')) + '</section>'
}).join('\n')
const html = `<!doctype html>
<html lang="en"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; base-uri 'none'; form-action 'none'">
<title>Build Jumpmaster · One prompt for macOS</title>
<style>
*{box-sizing:border-box}
body{margin:0;color:#182842;background:#f9fafc;font:17px/1.65 -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
header{background:#102749;color:white}
.wrap{max-width:1120px;margin:auto;padding:0 34px}
header .wrap{position:relative;overflow:hidden;padding-top:52px;padding-bottom:50px}
small,.brand,b,dt,code,pre{font-family:ui-monospace,SFMono-Regular,Menlo,monospace}
.brand,small{font-size:12px;letter-spacing:1.5px;font-weight:700;color:#225dc3}
.brand{color:#9edffa}
svg{position:absolute;right:25px;top:8%;width:28%;height:86%}
h1,h2{line-height:1.08;letter-spacing:-.045em;margin:.32em 0 .42em}
h1{font-size:clamp(40px,6vw,72px)}
h2{font-size:clamp(25px,3.4vw,36px)}
header p{color:#daebff;max-width:65%;margin:0 0 24px}
button{font:inherit;font-weight:600;color:#122944;border:none;border-radius:10px;padding:10px 18px;cursor:pointer;background:#a3e5ff}
button:hover{background:white}
header a{color:white;margin-left:20px;font-size:15px;text-underline-offset:4px}
#feedback{display:block;margin-top:9px;font-size:14px;color:#aeddf4;min-height:1.4em}
main{display:grid;grid-template-columns:242px 1fr;gap:54px}
nav{position:sticky;top:20px;align-self:start;padding:38px 0}
nav a{display:block;color:#304562;text-decoration:none;font-weight:550;font-size:15px;padding:6px 2px}
nav a:hover,nav a:focus{color:#1258c2;text-decoration:underline}
nav b{font-size:12px;margin-right:12px;color:#537197}
article{padding:24px 0 74px;min-width:0;overflow-wrap:anywhere}
section{border-top:1px solid #d5dfea;margin-top:34px;padding-top:26px}
li{padding-left:6px;margin:13px 0}
li::marker{color:#2364c6}
ul,ol{padding-left:1.2em}
code,pre,dt{font-size:.91em}
code{color:#14468e;background:#e7f0ff;padding:2px 4px;border-radius:4px}
pre{background:#102749;color:#e0f4ff;padding:18px;border-radius:12px;white-space:pre-wrap;overflow-wrap:anywhere}
dt{color:#184e98;font-weight:bold}
dd{margin:2px 0 15px}
textarea{width:100%;height:48vh;font-size:16px}
@media(max-width:820px){svg{display:none}header p{max-width:100%}.wrap{padding:0 21px}main{display:block}nav{position:static;display:grid;grid-template-columns:repeat(auto-fit,minmax(180px,1fr));padding:18px 0 0}nav a{font-size:14px;padding:3px 0}article{padding-top:8px}header .wrap{padding-top:32px;padding-bottom:22px}header a{margin-left:10px}button{font-size:15px;padding:9px 12px}}
@media print{nav,svg,button,header a,#feedback{display:none}main{display:block}body{font-size:11pt}header,header p{background:#fff;color:#111}section{break-before:page}}
</style></head><body>
<header><div class="wrap">
<div class="brand">MACOS &nbsp; / &nbsp; MCP &nbsp; / &nbsp; 09 PHASES</div>
<h1>Build Jumpmaster</h1>
<p>Give a coding assistant this single prompt in an empty project on your Mac. It asks for an independent Skydive connector with ten tools. Review the generated code before granting desktop access.</p>
<svg viewBox="0 0 300 300" aria-hidden="true" fill="none" stroke="#a3e5ff" stroke-width="2.5" stroke-linejoin="round"><g transform="rotate(14 150 150)"><circle cx="150" cy="150" r="135" stroke-opacity=".25" stroke-dasharray="2 6"/><path d="M40 149a110 110 0 0 1 220 0Q236 126 209 149Q150 119 91 149Q65 126 40 149Z" fill="#3979e8"/><path d="M91 149Q92 51 150 39Q208 51 209 149M40 149L137 226M91 149L137 226M209 149L163 226M260 149L163 226"/><path d="M130 221h40v31h-40z" fill="#a3e5ff"/></g></svg>
<button id="copy" type="button">Copy full prompt</button><a id="save" download="Jumpmaster-Prompt.txt" href="data:text/plain;charset=utf-8,${encodeURIComponent(source)}">Save .txt</a>
<span role="status" id="feedback">One prompt · All nine phases · Works offline</span>
<textarea aria-label="Full prompt for manual copying" id="raw" hidden readonly>${escape(source)}</textarea>
</div></header>
<main class="wrap"><nav aria-label="Jump to a phase">${links}</nav>
<article>${blocks(intro)}${body}</article></main>
<script>
const raw = document.getElementById('raw')
const feedback = document.getElementById('feedback')
document.getElementById('copy').addEventListener('click', async () => {
  try {
    await navigator.clipboard.writeText(raw.value)
    feedback.textContent = 'Copied all nine phases. Paste once into your coding assistant.'
  } catch {
    raw.hidden = false
    raw.focus()
    raw.select()
    feedback.textContent = 'Full prompt selected. Press Command+C to copy, or use Save .txt.'
  }
})
</script></body></html>`
mkdirSync('dist', {recursive:true})
writeFileSync('dist/Jumpmaster-Prompt.html', html)
writeFileSync('dist/Jumpmaster-Prompt.txt', source)
console.log('Built the standalone prompt page and text file.')
