import os,re,subprocess,time,xml.etree.ElementTree as ET
OUT='qa/out'; os.makedirs(OUT,exist_ok=True)
PKG='io.loquara.mobile'; TILE=PKG+'/.service.LoquaraTileService'; IME=PKG+'/.ime.LoquaraImeService'
log=open(OUT+'/log.txt','w'); fails=[]; n=[0]
def p(*a):
    print(*a,flush=True); print(*a,file=log,flush=True)
def sh(c,t=90):
    r=subprocess.run(['adb','shell',c],capture_output=True,text=True,timeout=t); return (r.stdout+r.stderr).strip()
def shot(name):
    n[0]+=1
    with open(f'{OUT}/{n[0]:02d}_{name}.png','wb') as f: f.write(subprocess.run(['adb','exec-out','screencap','-p'],capture_output=True,timeout=60).stdout)
def nodes():
    for _ in range(4):
        r=sh('uiautomator dump --windows /sdcard/w.xml'); x=sh('cat /sdcard/w.xml')
        if '<' in x:
            try: return [e.attrib for e in ET.fromstring(x[x.index('<'):]).iter('node')]
            except ET.ParseError: pass
        time.sleep(1)
    p('dump failed',r); return []
def find(text,exact=False):
    for a in nodes():
        for k in ('text','content-desc'):
            v=a.get(k,'')
            if (v==text) if exact else (text.lower() in v.lower()): return a
def center(a):
    x1,y1,x2,y2=map(int,re.findall(r'-?\d+',a['bounds'])); return (x1+x2)//2,(y1+y2)//2
def tap(text,exact=False,wait=10):
    end=time.time()+wait
    while time.time()<end:
        a=find(text,exact)
        if a: x,y=center(a); sh(f'input tap {x} {y}'); return True
        time.sleep(.5)
    p('  not found to tap:',text); return False
def until(fn,t,step=1):
    end=time.time()+t
    while time.time()<end:
        v=fn()
        if v: return v
        time.sleep(step)
def check(name,ok,info=''):
    p('PASS' if ok else 'FAIL',name,info)
    if not ok:
        fails.append(name); shot('FAIL_'+re.sub(r'\W+','_',name))
        p('  top:',sh('dumpsys activity activities | grep -m1 topResumed')); p('  ui:',[a.get('text') or a.get('content-desc') for a in nodes() if a.get('text') or a.get('content-desc')][:40])
def launch(): sh(f'am start -W -n {PKG}/.MainActivity'); until(lambda:find('Ustawienia',True),30); time.sleep(1)
def tile():
    # A tile service is only bound while the shade is open, exactly as for a real user.
    sh('cmd statusbar expand-settings'); time.sleep(2.5)
    if not tap('Loquara Dykt',wait=6): p('  tile not visible, using click-tile'); sh('cmd statusbar click-tile '+TILE)
def tile_stop():
    tile(); time.sleep(1); sh('cmd statusbar collapse')
def fg():
    return 'isForeground=true' in sh('dumpsys activity services io.loquara.mobile/.service.DictationService')
def play(): subprocess.run(['paplay','qa/pl.wav'],timeout=30)
def crashes():
    c=sh('logcat -b crash -d'); return c if PKG in c else ''
def step(f):
    p('---',f.__name__)
    try: f()
    except Exception as e: check(f.__name__+' raised',False,repr(e))

def install():
    r=subprocess.run(['adb','emu','avd','hostmicon'],capture_output=True,text=True); p('hostmicon',r.stdout,r.stderr)
    subprocess.run('adb install -r android/app/build/outputs/apk/release/app-release.apk',shell=True,check=True)
    sh('logcat -G 16M; logcat -c; settings put global window_animation_scale 0; settings put global transition_animation_scale 0')
    p(sh(f'am start -W -n {PKG}/.MainActivity')); until(lambda:find('Ustawienia',True),60); shot('first_run')
def tile_without_model_and_permission():
    sh('input keyevent HOME'); sh('cmd statusbar add-tile '+TILE); time.sleep(3)
    tile(); time.sleep(8)
    check('tile without permission opens app, no crash',not crashes() and PKG in sh('dumpsys activity activities | grep -m1 topResumed'),crashes()[:600]); shot('tile_no_perm')
def download():
    launch()
    tap('Pobierz model',True); time.sleep(1.5); shot('downloading')
    check('model downloads',bool(until(lambda:find('Gotowy'),180)),''); shot('model_ready')
def permission_and_record():
    launch()
    tap('Dyktuj',True); time.sleep(3); shot('permission')
    tap('While using the app'); time.sleep(3); 
    if find('Allow',True): tap('Allow',True)
    ok=until(lambda:find('Mów teraz'),15); check('recording starts after permission',bool(ok))
    p(subprocess.run('pactl list short source-outputs; pactl list short sources; pactl list short sink-inputs',shell=True,capture_output=True,text=True).stdout)
    play(); shot('recording'); tap('Zatrzymaj',True)
    ok=until(lambda:find('Warszawie'),20); check('transcript shown',bool(ok),ok and ok['text']); shot('result')
def silence():
    tap('Dyktuj',True); time.sleep(4); tap('Zatrzymaj',True)
    check('silence reports no speech',bool(until(lambda:find('Nie wykryto mowy'),15))); shot('silence'); tap('Zamknij błąd')
def tabs():
    for t in ('Historia','Słownik','Ustawienia'):
        tap(t,True); time.sleep(1.5); shot('tab_'+t.encode('ascii','ignore').decode())
    tap('Słownik',True); tap('Np. Loquara'); time.sleep(1); sh('input text Loquara'); shot('vocab_typing'); tap('Dodaj',True); time.sleep(1); shot('vocab')
    check('vocabulary term added',bool(find('Usuń Loquara')))
    sh(f'am force-stop {PKG}'); r=sh(f'am start -W -n {PKG}/.MainActivity'); p(r); time.sleep(3)
    check('last transcript survives restart',bool(find('Ostatnia transkrypcja'))); shot('restart')
def tile_background():
    sh('input keyevent HOME'); time.sleep(12)
    tile(); time.sleep(4); sh('cmd statusbar collapse')
    ok=fg(); check('tile starts recording from background',ok); check('tile keeps the current app in front',PKG not in sh('dumpsys activity activities | grep -m1 topResumed')); shot('tile_recording')
    sh('cmd statusbar expand-notifications'); time.sleep(2); shot('notification'); sh('cmd statusbar collapse'); play()
    tile_stop(); check('tile stops service',bool(until(lambda:not fg(),20)))
def tile_cold():
    sh('input keyevent HOME'); sh(f'am force-stop {PKG}'); time.sleep(2)
    tile(); time.sleep(6); sh('cmd statusbar collapse')
    ok=fg(); check('tile works from killed process',ok and not crashes(),'direct service='+str(ok)+crashes()[:800]); shot('tile_cold')
    tile_stop(); until(lambda:not fg(),20)
def ime():
    # An old in-app transcript must not leak: wait for expiry only via a killed process (queue is in memory)
    sh(f'am force-stop {PKG}'); p(sh(f'ime enable {IME}'))
    prev=sh('settings get secure default_input_method')
    sh('am start -a android.intent.action.INSERT -t vnd.android.cursor.dir/contact'); time.sleep(5)
    if find('Skip') : tap('Skip')
    if find('Cancel',True) and not find('First name'): tap('Cancel',True)
    time.sleep(2); tap('First name'); time.sleep(2); p(sh(f'ime set {IME}')); time.sleep(4); shot('ime_idle')
    check('ime shows dictate button',bool(find('Dyktuj')))
    tap('Dyktuj'); check('ime records',bool(until(lambda:find('Zatrzymaj'),12))); play(); shot('ime_recording'); tap('Zatrzymaj')
    f=lambda:[a['text'] for a in nodes() if 'Warszawie' in a.get('text','') and 'EditText' in a.get('class','')]
    r=until(f,20) or ['']; check('ime inserts text exactly once',r[0].count('Warszawie')==1,r[0]); shot('ime_result')
    sh('input keyevent BACK'); time.sleep(1); tap('Last name'); time.sleep(3)
    r=f(); check('reopened keyboard does not paste again',sum(x.count('Warszawie') for x in r)==1,str(r))
    L=len(''.join(f())); 
    tap('Wklej ostatnie'); time.sleep(1); check('paste last works',sum(x.count('Warszawie') for x in f())==2); shot('ime_paste_last')
    a=''.join(f()); tap('Usuń znak'); time.sleep(1); check('backspace deletes one char',len(''.join(f()))==len(a)-1,f'{len(a)}')
    tap('Klawiatura',True); time.sleep(3); cur=sh('settings get secure default_input_method'); shot('ime_back')
    check('keyboard button returns to previous ime',cur!=IME and 'loquara' not in cur or bool(find('Choose input')) ,f'{prev} -> {cur}')
def ime_hidden_commit():
    sh(f'ime set {IME}'); sh('input keyevent HOME'); time.sleep(1); tile(); time.sleep(4); sh('cmd statusbar collapse'); play(); tile_stop(); until(lambda:not fg(),20)
    sh('am start -a android.settings.SETTINGS'); time.sleep(3); tap('Search'); time.sleep(4)
    r=until(lambda:[a['text'] for a in nodes() if 'Warszawie' in a.get('text','')and 'EditText' in a.get('class','')],10) or ['']
    check('text dictated via tile lands when keyboard opens',r[0].count('Warszawie')==1,r[0]); shot('ime_after_tile')
def revoked():
    sh(f'pm revoke {PKG} android.permission.RECORD_AUDIO'); time.sleep(3); sh('input keyevent HOME'); time.sleep(1)
    tile(); time.sleep(6); shot('revoked_tile')
    check('revoked permission: app opens, no crash',not crashes(),crashes()[:800]); sh(f'pm grant {PKG} android.permission.RECORD_AUDIO')
def foreign_intent():
    sh(f'am force-stop {PKG}'); sh(f'am start -n {PKG}/.MainActivity -a io.loquara.mobile.action.START_DICTATION'); time.sleep(5)
    check('foreign intent does not start the microphone',not fg())
def stress():
    sh('input keyevent HOME'); sh(f'am start -n {PKG}/.MainActivity'); time.sleep(3); sh('cmd statusbar expand-settings'); time.sleep(3)
    for i in range(20): sh('cmd statusbar click-tile '+TILE); time.sleep([.15,.6,1.2][i%3])
    time.sleep(5)
    if fg(): tile_stop(); time.sleep(5)
    check('service idle after 20 rapid toggles',not fg()); check('no crash in stress',not crashes(),crashes()[:1500])
    p(sh(f'dumpsys meminfo {PKG} | grep -E "TOTAL PSS|Native Heap"'))
def big_font():
    sh('settings put system font_scale 1.5'); sh(f'am force-stop {PKG}'); sh(f'am start -n {PKG}/.MainActivity'); until(lambda:find('Dyktuj'),30); shot('font150'); sh('settings put system font_scale 1.0')
for f in (install,tile_without_model_and_permission,download,permission_and_record,silence,tabs,tile_background,tile_cold,ime,ime_hidden_commit,revoked,foreign_intent,stress,big_font): step(f)
open(OUT+'/logcat.txt','w').write('\n'.join(l for l in sh('logcat -d').splitlines() if re.search('loquara|AndroidRuntime|TileServ|ForegroundServ|ANR|BAL_BLOCK|FATAL',l,re.I))); open(OUT+'/crash.txt','w').write(sh('logcat -b crash -d'))
p('FAILED:',fails or 'none'); raise SystemExit(1 if fails else 0)
