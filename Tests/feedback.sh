#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p build
export CFFIXED_USER_HOME="$(mktemp -d "$PWD/build/feedback-home.XXXXXX")"
export PYTHONDONTWRITEBYTECODE=1
cp -R Resources/*.lproj build/
ruby -ryaml -e '
  {"bug"=>%w[version platform steps expected actual report], "feature"=>%w[scenario effect]}.each do |name, ids|
    form = YAML.safe_load(File.read(".github/ISSUE_TEMPLATE/#{name}.yml"))
    fields = form.fetch("body").drop(1)
    abort unless fields.map { |f| f["id"] } == ids
    abort if fields.any? { |f| f.dig("validations", "required") && f["id"] != "scenario" }
  end
  puts "OK YAML forms and optional fields"'
xcrun clang -Os -fobjc-arc -fblocks -mmacosx-version-min=12.0 -ISources -framework Cocoa \
    -DFOLIO_FEEDBACK_TEST Sources/{Feedback,Diagnostics,Localization}.m Tests/feedback_test.m -o build/FeedbackTest
python3 - <<'PY'
import os, sys, subprocess
from pathlib import Path
sys.path.insert(0, "Tests")
from test_folio import Books, APP
b = Books()
b.setUp()
try:
    b.html('<p>книга X</p><a href="https://private.invalid/secret">text</a>')
    b.i.write_text(b.i.read_text().replace('Книга','книга X'))
    subprocess.run([APP,'--convert',b.i,b.o,'--title','книга X'], check=True)
    history = Path(os.environ["CFFIXED_USER_HOME"])/'Library/Application Support/app.folio.htmltoepub/Operations'
    record, = history.glob("*.f1")
    subprocess.run(["build/FeedbackTest",record.stem],check=True)
finally:
    b.doCleanups()
PY
python3 - <<'PY'
from email import policy
from email.parser import BytesParser
from pathlib import Path
import os
for category in ('Bug report', 'Feature request', 'Other'):
    msg = BytesParser(policy=policy.default).parsebytes((Path(os.environ['CFFIXED_USER_HOME']) / category).read_bytes())
    assert not msg.defects and msg['To'] == 'paul.vin.95+folio@gmail.com'
    assert msg['Subject'].startswith('[Folio] ' + category + ' — ')
    assert msg.get_body().get_content().startswith('Тест + café\n東京')
    files = list(msg.iter_attachments())
    assert len(files) == int(category == 'Bug report')
    if files:
        assert files[0].get_filename() == 'Folio.txt'
        assert files[0].get_content().startswith('Operation ')
print('MIME drafts, exact recipient, Unicode and consent OK')
PY
