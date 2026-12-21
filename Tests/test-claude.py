"""Synthetic task metadata and disposable workers. No live requests or power changes."""
from pathlib import Path
import datetime, json, os, plistlib, shutil, sqlite3, subprocess, tempfile, time, uuid
root = Path(__file__).resolve().parents[1]
with tempfile.TemporaryDirectory(dir=root) as tmp:
    base = Path(tmp)
    config = base / "settings.plist"
    defaults = plistlib.loads((root / "Assets/Defaults.plist").read_bytes())
    config.write_bytes(plistlib.dumps(defaults))
    source = (root / "Source/StayOnHelper.m").read_text().replace("NSHomeDirectory()", '@"'+tmp+'"')
    # Use a predictable power source in the disposable helper, including on batteryless runners.
    assert source.count("Power p=power();") == 1
    source = source.replace("Power p=power();",
                            'Power p={atoi(getenv("TEST_BATTERY")),NO,NSProcessInfoThermalStateNominal};')
    (base / "fixture.m").write_text(source)
    subprocess.run(["clang","-fobjc-arc","-O2",base/"fixture.m","-o",base/"fixture","-framework","IOKit","-framework","CoreGraphics","-framework","Foundation","-lsqlite3"],check=True)
    subprocess.run(["clang","-x","c","-","-o",base/"claude"],input=b'#include <unistd.h>\nint main(void){sleep(60);return 0;}',check=True)
    shutil.copy(base/"claude",base/"codex")
    sessions = base/".claude/sessions"
    sessions.mkdir(parents=True)
    projects = base/".claude/projects/example"
    projects.mkdir(parents=True)
    codex = base/".codex"
    (codex/"sessions").mkdir(parents=True)
    rollout = codex/"sessions/rollout.jsonl"
    rollout.touch()
    worker = subprocess.Popen([base/"claude"])
    other = subprocess.Popen([base/"codex"],stdin=rollout.open())
    try:
        now = int(time.time())
        meta = sessions / (str(worker.pid)+".json")
        session = str(uuid.uuid4())
        record = dict(pid=worker.pid,sessionId=session,updatedAt=now*1000,startedAt=(now+1)*1000,status="busy",entrypoint="claude-desktop")
        def write(**change):
            meta.write_text(json.dumps(dict(record,**change)))
        def expect(codex_count,claude_count,label,battery=80):
            p=subprocess.run([base/"fixture"],capture_output=True,text=True,
                             env=dict(os.environ,TEST_BATTERY=str(battery)))
            assert f'Codex {codex_count} | Claude {claude_count} |' in p.stdout,(p.stdout,p.stderr)
            if battery < 0:
                assert p.stdout.startswith('battery unavailable'),p.stdout
            elif codex_count>0 or claude_count>0:
                assert p.returncode==0 and p.stdout.startswith('requesting lid override'),p.stdout
            else:
                assert not p.stdout.startswith('requesting lid override'),p.stdout
            print(label,"OK")
        write()
        expect(-1,1,"Claude without Codex installed")
        expect(-1,1,"Claude cannot override a missing battery",battery=-1)
        db=sqlite3.connect(codex/"state_5.sqlite")
        db.execute('CREATE TABLE threads(id TEXT,rollout_path TEXT,updated_at_ms INTEGER,archived INT)')
        db.execute('INSERT INTO threads VALUES(?,?,?,0)',('test',str(rollout),now*1000))
        db.commit()
        hist=sqlite3.connect(codex/"thread_history_1.sqlite")
        hist.execute('CREATE TABLE thread_turns(thread_id TEXT,rollout_ordinal INT,status TEXT,started_at INT,completed_at INT)')
        hist.execute('INSERT INTO thread_turns VALUES("test",1,"inProgress",?,NULL)',(now+1,))
        hist.commit()
        expect(1,1,"simultaneous Codex and Claude work")
        config.write_bytes(plistlib.dumps(dict(defaults,MonitorClaude=False)))
        expect(1,0,"Claude switch off")
        config.write_bytes(plistlib.dumps(dict(defaults,MonitorCodex=False)))
        expect(0,1,"Codex switch off")
        config.write_bytes(plistlib.dumps(dict(defaults,Enabled=False)))
        expect(0,0,"master pause")
        config.write_bytes(plistlib.dumps({k:v for k,v in defaults.items() if not k.startswith('Monitor')}))
        expect(1,1,"upgrade keeps both enabled")
        hist.execute('UPDATE thread_turns SET status="completed"');hist.commit()
        expect(0,1,"Codex finishes before Claude")
        write(entrypoint="cli")
        expect(0,1,"native CLI session")
        for state in ("idle","waiting","unknown","completed"):
            write(status=state);expect(0,0,state)
        write(procStart="Sat Jan  1 00:00:00 2000")
        expect(0,0,"reused PID")
        write(pid=other.pid)
        expect(0,0,"mismatched PID")
        meta.write_text('{')
        expect(0,0,"incomplete file")
        write(updatedAt=(now-3700)*1000)
        expect(0,0,"stale busy status")
        transcript = projects/(session+".jsonl")
        transcript.touch()
        expect(0,1,"long task with recent file activity")
        os.utime(transcript,(now-3700,now-3700))
        expect(0,0,"silent long task")
        write()
        worker.terminate(); worker.wait()
        expect(0,0,"worker exited")
    finally:
        for proc in (worker,other):
            if proc.poll() is None: proc.terminate()
            proc.wait()
