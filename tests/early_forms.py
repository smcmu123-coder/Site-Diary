import asyncio, datetime, json
from playwright.async_api import async_playwright
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True)
        # a fixed Wednesday, so the day it uses is never a bank holiday
        await ctx.clock.set_fixed_time(datetime.datetime(2026, 12, 16, 10, 0))
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        await ctx.add_init_script("""if(location.href.includes('localhost')){
          const iso = d => d.toISOString().slice(0,10); const t = new Date();
          // a working day this week that isn't the toolbox talk's day (Monday)
          let d = new Date(t); while([0,6,1].includes(d.getDay())) d.setDate(d.getDate()-1);
          window.__D__ = iso(d); const W = new Date(d); W.setDate(W.getDate()-20);
          window.__DEMO__=true; localStorage.setItem('sitehub-installed','1');
          window.__SEED__={job:"Test Job",labour:[],plant:[],startDate:iso(W),
            records:[{id:"rec_tbt",form:"toolboxtalk",date:iso(d),job:"Test Job",status:"draft",data:{topic:"Working near plant"}}]};
        }""")
        pg = await ctx.new_page(); errs=[]
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        D = await pg.evaluate("window.__D__")
        tasks = await pg.evaluate(f"dayTasks('{D}').map(x=>x.key+':'+(x.started?'started':x.done?'done':'todo'))")
        check("Toolbox talk saved for a non-toolbox day shows on that day's list", "toolboxtalk:started" in tasks, tasks)
        await pg.evaluate(f"go('home',{{date:'{D}'}},'reset')"); await pg.wait_for_timeout(300)
        btn = pg.locator(f'#app [data-startf="toolboxtalk"][data-d="{D}"]')
        check("It's on Today, under its day", await btn.count()>=1)
        if await btn.count():
            await btn.first.click(); await pg.wait_for_timeout(400)
            check("Opening it brings back the saved draft", await pg.evaluate("formState && formState.id")=="rec_tbt", await pg.evaluate("formState && formState.id"))
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
