"""A dashboard phone that's behind: figures come in before the photos, the time
shows its date, and closing the app part way keeps what had already arrived.
Runs against a stand-in for the cloud. Set ROWS=file.json to use other records."""
import asyncio, base64, hashlib, json, os, re, datetime as dt
from playwright.async_api import async_playwright
JOB="job-1"; NAME="Test Job"; today=dt.date.today()
def day(n): return (today-dt.timedelta(days=n)).isoformat()
def made():
    rows=[]; t=dt.datetime.now(dt.timezone.utc)-dt.timedelta(days=9)
    def add(kind,id_,data):
        nonlocal t; t+=dt.timedelta(minutes=20)
        rows.append(dict(kind=kind,item_id=id_,data=dict(data,id=id_),deleted=False,client_stamp=int(t.timestamp()*1000),updated_at=t.isoformat()))
    add("labour","lb_1",{"name":"Joe Bloggs","onDate":day(9),"offDate":""})
    for i in range(230):
        add("progress",f"pp_{i}",{"src":f"sbimg:co/{JOB}/{i:040x}.jpg","date":day(1),"takenAt":1})
    for i in range(3):
        add("plant",f"pl_{i}",{"item":"8t excavator","fleetNo":f"EX{i}","type":"Excavator","onDate":day(9),"offDate":"","docs":[{"src":f"sbimg:co/{JOB}/{900+i:040x}.jpg"}]})
    return rows
ROWS=json.load(open(os.environ["ROWS"])) if os.environ.get("ROWS") else made()
META=json.loads(os.environ.get("JOBROW","null")) or {"id":JOB,"code":"CG000","name":NAME,"status":"live","principal_contractor":"PC","start_date":day(9),"end_date":day(-60)}
# photos are filed under a fingerprint of what's in them, so give each stand-in one that matches
PHOTOS={}
def named(m):
    old=m.group(1); ext=old.rsplit(".",1)[1]; mime={"jpg":"image/jpeg","png":"image/png","webp":"image/webp","pdf":"application/pdf"}[ext]
    body=(old*400).encode()[:20000]
    path=f"co/{META['id']}/"+hashlib.sha256(f"data:{mime};base64,{base64.b64encode(body).decode()}".encode()).hexdigest()[:40]+"."+ext
    PHOTOS[path]=[mime,old]; return "sbimg:"+path
ROWS=json.loads(re.sub(r'sbimg:([^"]+)',named,json.dumps(ROWS)))
CURSOR=os.environ.get("CURSOR"); DELAY=int(os.environ.get("DELAY","400"))
FAKE="""
window.__dl=[]; window.__delay=%d; window.__offline=false;
window.__install=(rows, job, role)=>{
  const q=(table)=>{ const f={}; const api={select(){return api},order(){return api},eq(k,v){f[k]=v;return api},gt(k,v){f.gt=v;return api},limit(n){f.n=n;return api},
    then(a,b){ return new Promise(r=>setTimeout(r,60)).then(()=>{
      if(window.__offline) throw new Error("Failed to fetch");
      if(table==="jobs") return {data:[job],error:null};
      if(table==="item_kind_modules") return {data:[],error:null};
      if(table==="job_items"){ let d=rows.filter(x=>(!f.kind||x.kind===f.kind)&&(!f.gt||Date.parse(x.updated_at)>Date.parse(f.gt))); return {data:JSON.parse(JSON.stringify(d.slice(0,f.n||1e9))),error:null}; }
      return {data:[],error:null}; }).then(a,b); } , upsert(){ return Promise.resolve({error:null}); } }; return api; };
  window.sitehubAuth=window.sitehubAuth||{};
  sitehubAuth.user={id:"u",name:"Jack Test",email:"j@x",role:role,rank:80,companyId:"co"};
  sitehubAuth.can=()=>null;
  sitehubAuth.client={from:q,rpc:()=>Promise.resolve({data:[],error:null}),storage:{from:()=>({download:async p=>{ window.__dl.push(p); await new Promise(r=>setTimeout(r,window.__delay));
     if(window.__offline) return {data:null,error:new Error("Failed to fetch")};
     const [mime,seed]=window.__photos[p]; return {data:new Blob([new TextEncoder().encode(seed.repeat(400)).slice(0,20000)],{type:mime}),error:null}; },upload:async()=>({error:null})})}};
  window.syncReady=()=>true;
};""" % DELAY
fails=0
def check(n,ok,d=""):
    global fails; fails+=0 if ok else 1
    print(("PASS " if ok else "FAIL ")+n+(f"  — {d}" if d!="" else ""))
async def main():
    async with async_playwright() as p:
        b=await p.chromium.launch(); ctx=await b.new_context(viewport={"width":390,"height":844})
        await ctx.add_init_script("if(location.href.includes('localhost')){window.__DEMO__=true;localStorage.setItem('sitehub-installed','1');}")
        await ctx.route("**/*",lambda r:r.continue_() if "localhost" in r.request.url else r.abort())
        async def openapp():
            pg=await ctx.new_page(); pg.errs=[]; pg.on("pageerror",lambda e:pg.errs.append(str(e)))
            await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
            await pg.evaluate(FAKE+";0")
            await pg.evaluate("([r,j,p])=>{ __photos=p; __install(r,j,'contracts_manager'); }",[ROWS,META,PHOTOS])
            return pg
        head=lambda pg: pg.locator("#app .hd").inner_text()
        figs=lambda pg: pg.evaluate("jobsDashView && (()=>{const n=allJobs()[0]; const r=jobSummary(n); return {ops:r.ops,plant:r.plant,overdue:r.overdue,hrs:r.hrs,exams:r.exams}})()")
        counts=lambda pg: pg.evaluate("Object.fromEntries(CLOUD_KINDS.map(k=>[k,(DB[k]||[]).length]).filter(x=>x[1]))")
        pg=await openapp()
        await pg.evaluate("""([name,id,cur])=>{ DB.job=name; DB.config.jobs=[name]; DB.records=[];DB.plant=[];DB.labour=[];DB.progress=[];DB.defects=[];
            const c=syncCfg(); c.jobs={[name]:id}; if(cur){c.cursor[id]=cur;} c.lastPull=Date.now()-9*864e5; go('jobs',undefined,'reset'); }""",[META["name"],META["id"],CURSOR])
        old=await head(pg); oldday=(today-dt.timedelta(days=9)).strftime("%d/%m/%Y")
        check("an old update shows its date", oldday in old, old.split("\n")[-1])
        if CURSOR:
            await pg.evaluate("""([rows,name,id,cur])=>{ return (async()=>{ const d=window.__delay; window.__delay=0; for(const r of JSON.parse(JSON.stringify(rows)).filter(r=>r.updated_at<=cur)) await cloudApply(r,name,id); window.__delay=d; render(); window.__dl=[]; })(); }""",[ROWS,META["name"],META["id"],CURSOR])
            print("   before:",await figs(pg))
        await pg.evaluate("()=>{ window.__p=syncPull(true).then(ok=>{window.__ok=ok; render();}); render(); }")
        check("says it's updating", "updating" in await head(pg))
        await pg.wait_for_timeout(1500)
        h=await head(pg); f1=await figs(pg); n1=await pg.evaluate("[__dl.length, window.__ok]")
        check("today's date shows before the photos are in", today.strftime("%d/%m/%Y") in h and n1[1] is None, h.split("\n")[-1]+f", {n1[0]} photos so far")
        print("   early figures:",f1)
        await pg.wait_for_timeout(3500)
        part=await pg.evaluate("[new Set(__dl).size, __dl.length]"); mid=await pg.evaluate("window.__ok===undefined"); await pg.close()      # closed part way
        check("closed part way", mid, f"{part[0]} photos fetched")
        pg=await openapp(); kept=await counts(pg); await pg.evaluate("go('jobs',undefined,'reset')")
        check("what had arrived is still there after closing", kept.get("progress",0)+kept.get("records",0)>20, kept)
        await pg.evaluate("()=>{ window.__p=syncPull(true).then(ok=>{window.__ok=ok; render();}); }")
        await pg.evaluate("__p"); f2=await figs(pg); dl=await pg.evaluate("[__dl.length,new Set(__dl).size]")
        check("finishes next time", await pg.evaluate("__ok===true && !Object.keys(cloudWaiting).length"))
        check("early figures were the final ones", f1==f2, f2)
        total=len({x for r in ROWS if not r["deleted"] for x in re.findall(r'sbimg:([^"]+)',json.dumps(r["data"]))})
        check("doesn't start again from the beginning", dl[0]<total*0.9 and dl[0]==dl[1], f"{dl[0]} of {total} photos fetched second time")
        check("every photo is in place", await pg.evaluate("!JSON.stringify(CLOUD_KINDS.map(k=>DB[k]||[])).includes('sbimg:')"))
        live={}
        for r in ROWS:
            if not r["deleted"] and r["kind"][0]!="_": live[r["kind"]]=live.get(r["kind"],0)+1
        got=await counts(pg)
        if not CURSOR: check("nothing missed", all(got.get(k,0)==v for k,v in live.items()), got)
        else: print("   cloud:",live,"\n   phone:",got)
        await pg.evaluate("__dl.length=0"); await pg.evaluate("syncPull(true)")
        check("another refresh fetches nothing again", await pg.evaluate("__dl.length")==0)
        sends=await pg.evaluate("(async()=>{ let sent=[]; const c=sitehubAuth.client, f=c.from; c.from=t=>{const a=f(t); a.upsert=r=>{sent.push(...r); return Promise.resolve({error:null})}; return a}; await syncPush(true); c.from=f; return sent.filter(x=>x.kind[0]!=='_').map(x=>[x.kind,x.item_id,x.deleted]); })()")
        check("sends nothing back, least of all a deletion", not [x for x in sends if x[2]] and (bool(CURSOR) or not sends), f"{len(sends)} sent")
        await pg.evaluate("window.__offline=true"); await pg.wait_for_timeout(20); await pg.evaluate("syncPull(true)"); await pg.evaluate("render()")
        check("says so when it can't update", "couldn't update" in await head(pg), (await head(pg)).split("\n")[-1])
        # the same on everyone's Today page
        upd=lambda: pg.locator("#app .hm .upd").inner_text()
        for role,who in (("contracts_manager","contracts manager in a job"),("project_manager","project manager"),("site_manager","site manager"),("operative","operative")):
            await pg.evaluate("r=>{ window.__offline=false; sitehubAuth.user.role=r; sitehubAuth.user.rank=r==='operative'?10:50; dashInJob=true; DB.cloud.lastPull=Date.now()-9*864e5; cloudBusySince=0; go('home',undefined,'reset'); }",role)
            a=await upd(); await pg.evaluate("()=>{ window.__q=syncPull(true); }"); m=await upd(); await pg.evaluate("__q"); z=await upd()
            check(f"Today shows it: {who}", a==f"Updated {oldday} "+a[-5:] and "updating" in m and z.startswith("Updated "+today.strftime("%d/%m/%Y")) and "·" not in z, f"{a} → {m} → {z}")
            check(f"   on the right page: {who}", await pg.evaluate("isOperativeMode()")==(role=="operative"))
            await pg.screenshot(path=f"/tmp/{role}.png")
        await pg.evaluate("window.__offline=true"); await pg.wait_for_timeout(20); await pg.evaluate("syncPull(true)")
        check("Today says so when it can't update", "couldn't update" in await upd(), await upd())
        check("no errors", not pg.errs, pg.errs[:3] or "")
        await b.close(); print("FAILED" if fails else "ALL PASS")
asyncio.run(main())
