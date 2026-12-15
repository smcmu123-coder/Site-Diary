import asyncio, json
from playwright.async_api import async_playwright
SEED = {"job":"Test Job","records":[],"plant":[],"labour":[{"id":"lb_1","job":"Test Job","name":"Joe Bloggs","trade":"Groundworker","onDate":"2026-12-01","offDate":""}]}
SIG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
FILL = """(sig) => {
  for(let k=0;k<12;k++){
    const errs = validate(); const keys = Object.keys(errs); if(!keys.length) break;
    keys.forEach(path => {
      const f = getField(path); if(!f){ return; }
      let v = "Test";
      if(f.type==="yesno") v = false; else if(f.type==="number") v = 1;
      else if(f.type==="signature") v = {src:sig}; else if(f.type==="select") v = (f.options||["x"])[0];
      else if(f.type==="peoplepick"||f.type==="checkboxes") v = ["Joe Bloggs"];
      else if(f.type==="repeater"||f.type==="labourtable"||f.type==="planttable"||f.type==="photos") v = [];
      else if(f.type==="time") v = "08:00"; else if(f.type==="date") v = todayISO();
      else if(f.type==="duration") v = {h:1,m:0};
      else if(f.type==="check") v = {v:true};
      else if(f.type==="attendsign") v = [{id:"lb_1",name:"Joe Bloggs",sig:{src:sig,signedAt:Date.now()}}];
      setVal(path, v);
    });
  }
  return Object.keys(validate());
}"""
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True)
        await ctx.add_init_script("if(location.href.includes('localhost')){window.__DEMO__=true;window.__SEED__=" + json.dumps(SEED) + ";localStorage.setItem('sitehub-installed','1');}")
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        pg = await ctx.new_page(); errs=[]
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        for form in ["toolboxtalk","excavation","briefing","diary"]:
            await pg.evaluate(f"go('list',undefined,'reset'); startForm(todayISO(),'{form}')"); await pg.wait_for_timeout(400)
            left = await pg.evaluate(FILL, SIG)
            await pg.evaluate("render()"); await pg.wait_for_timeout(200)
            n0 = await pg.evaluate("DB.records.length")
            btn = pg.locator("#app [data-submit]")
            if not await btn.count(): check(f"{form}: submit button present", False); continue
            # double tap
            await btn.dispatch_event("click"); 
            try: await btn.dispatch_event("click", timeout=500)
            except Exception: pass
            await pg.wait_for_timeout(600)
            # briefing may ask about unsigned people
            if await pg.locator(".dlg").count():
                t = await pg.locator(".dlg").inner_text()
                if "Sign it off" in t: await pg.locator(".dlg button", has_text="Sign it off").click(); await pg.wait_for_timeout(500)
            n1 = await pg.evaluate("DB.records.length")
            vname = await pg.evaluate("view.name")
            check(f"{form}: one record saved from a double tap", n1-n0==1, f"added={n1-n0}, unfilled={left}")
            check(f"{form}: lands on the completed record", vname=="record", vname)
            body = await pg.locator("#app").inner_text()
            check(f"{form}: record shows it's signed", "Signed" in body)
            mark = await pg.evaluate("!!document.querySelector('.signedmark, .sm-wrap, .mark')")
            # reload persists
            rid = await pg.evaluate("view.id")
            await pg.reload(); await pg.wait_for_timeout(2500)
            st = await pg.evaluate(f"(DB.records.find(r=>r.id==='{rid}')||{{}}).status")
            check(f"{form}: still submitted after refresh", st=="submitted", st)
            await pg.evaluate(f"go('record',{{id:'{rid}'}})"); await pg.wait_for_timeout(300)
            body = await pg.locator("#app").inner_text()
            check(f"{form}: reopened record doesn't ask for a signature", "Tap to sign" not in body and "Signed" in body)
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
