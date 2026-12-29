#!/bin/zsh
set -eu
cd "${0:A:h}"
python3 - <<'PY'
import json,os,pathlib,shlex,shutil
home=pathlib.Path.home()
root=home/'Library/Application Support/AIWatch'
root.mkdir(mode=0o700,parents=True,exist_ok=True)
helper=root/'AIWatchSignal'
source=pathlib.Path('AIWatch.app/Contents/MacOS/AIWatchSignal')
if not helper.exists():
    with helper.open('xb') as output,source.open('rb') as f: shutil.copyfileobj(f,output)
    helper.chmod(0o700)
elif helper.read_bytes()!=source.read_bytes():
    raise SystemExit('AIWatchSignal already exists with different contents')
for provider,path,events in [('codex',home/'.codex/hooks.json',['PermissionRequest','PostToolUse','Stop','Interrupt']),('claude',home/'.claude/settings.json',['PermissionRequest','PostToolUse','Stop','PostToolUseFailure','PermissionDenied'])]:
    config={'hooks':{event:[{'hooks':[{'type':'command','command':shlex.quote(str(helper))+' '+provider,'timeout':2}]}] for event in events}}
    if path.exists():
        if json.loads(path.read_text())==config:continue
        print('Existing configuration preserved',path)
        continue
    with path.open('x') as f: json.dump(config,f,indent=2,ensure_ascii=False)
    print('Configured',provider)
PY
