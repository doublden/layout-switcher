#!/usr/bin/env python3
"""Exercise the exact browser fixture's JavaScript in a synthetic DOM.
This is a fixture self-test, not a test of the global keyboard event tap.
"""
from html.parser import HTMLParser
from pathlib import Path
import subprocess
import tempfile

class FixtureParser(HTMLParser):
    def __init__(self):
        super().__init__()
        self.ids = {}
        self.scripts = []
        self.in_script = False
        self.csp = ""
        self.count = 0

    def check(self, ok, reason):
        if not ok:
            raise AssertionError(reason)
        self.count += 1

    def handle_starttag(self, tag, attrs):
        data = dict(attrs)
        self.check(tag not in {"form", "iframe", "object", "embed"}, "no submission or embedded content")
        self.check(not any(a in data for a in ("src", "action", "formaction")), "no external resource or submission destination")
        if "id" in data:
            self.check(data["id"] not in self.ids, "unique IDs")
            self.ids[data["id"]] = tag
        if tag == "meta" and data.get("http-equiv", "").lower() == "content-security-policy":
            self.csp = data.get("content", "")
        if tag == "script":
            self.in_script = True
            self.scripts.append("")

    def handle_endtag(self, tag):
        if tag == "script":
            self.in_script = False

    def handle_data(self, data):
        if self.in_script:
            self.scripts[-1] += data

parser = FixtureParser()
parser.feed(Path(__file__).with_name("BrowserFixture.html").read_text())
parser.check(len(parser.scripts) == 1, "one inline script")
for directive in ("default-src 'none'", "connect-src 'none'", "form-action 'none'"):
    parser.check(directive in parser.csp, "restrictive fixture CSP: " + directive)
for field in ("plain", "search", "multi", "rich", "native", "plain-edit", "protected", "readonly", "readonly-edit"):
    parser.check(field in parser.ids and field + "-result" in parser.ids, "field/result pair: " + field)

mock = r"""
const fields = {};
const element = (id, valueElement=false, initial='') => {
    const result = {dataset:{}, textContent:valueElement?'':initial, addEventListener(){}};
    if(valueElement) result.value=initial;
    fields[id]=result;
    return result;
};
for(const id of ['plain','search','multi','protected','readonly','scenario']) element(id,true);
for(const id of ['rich','native','plain-edit','readonly-edit','reset','instructions']) element(id);
for(const id of ['plain','search','multi','rich','native','plain-edit','protected','readonly','readonly-edit']) element(id+'-result');
fields.scenario.value='en-ru';
const document = {getElementById:id=>fields[id],addEventListener(){}};
"""
tests = r"""
let checks=0;
function check(condition,label) { if(!condition) throw new Error(label); ++checks; }
const expected = {
  'en-ru':'привет', 'ru-en':'hello', 'ru-en-typo':'helo',
  'en-ru-typo':'приет', 'en-en':'hello', 'ru-ru':'привет'
};
function assign(id,value) {
    const f=fields[id]; if('value' in f) f.value=value; else f.textContent=value;
}
for(const [scenario,word] of Object.entries(expected)) {
  fields.scenario.value=scenario;
  reset();
  for(const id of ids) {
    const result=fields[id+'-result'].dataset;
    check(result.state==='idle',scenario+id+' starts empty');
    assign(id,word.slice(0,2));update();
    check(result.state==='idle',scenario+id+' prefix');
    assign(id,word+' ');update();
    check(result.state==='pass',scenario+id+' exact');
    assign(id,word+'\u00a0');update();
    check(result.state==='pass',scenario+id+' NBSP');
    assign(id,word+'  ');update();
    check(result.state==='diff',scenario+id+' extra space');
    assign(id,'incorrect ');update();
    check(result.state==='diff',scenario+id+' wrong');
  }
  assign('protected','ghbdtn ');update();
  check(fields['protected-result'].dataset.state==='pass',scenario+' protected unchanged');
  assign('protected','привет ');update();
  check(fields['protected-result'].dataset.state==='diff',scenario+' protected changed');
  for(const id of ['readonly','readonly-edit']) {
    check(fields[id+'-result'].dataset.state==='pass',scenario+' readonly unchanged');
    assign(id,'wrong');update();
    check(fields[id+'-result'].dataset.state==='diff',scenario+' readonly changed');
  }
  reset();
  check(ids.every(id=>value(id)===''),scenario+' reset content');
  check(value('protected')==='',scenario+' reset password');
  check(value('readonly')==='readonly fixture' && value('readonly-edit')==='readonly fixture',scenario+' reset readonly');
}
print('Browser fixture mock DOM: '+checks+'/'+checks+' checks passed');
"""
print(f"Browser fixture static HTML: {parser.count}/{parser.count} checks passed", flush=True)
jsc = Path("/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc")
if not jsc.exists():
    raise SystemExit("System JavaScriptCore CLI is unavailable")
with tempfile.TemporaryDirectory() as directory:
    path = Path(directory) / "fixture-test.js"
    path.write_text(mock + "\n" + parser.scripts[0] + "\n" + tests)
    subprocess.run([str(jsc), str(path)], check=True)
