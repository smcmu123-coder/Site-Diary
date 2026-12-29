import asyncio, json, datetime
from playwright.async_api import async_playwright
SIG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True)
        # a fixed Wednesday, so the day before is never a bank holiday
        await ctx.clock.set_fixed_time(datetime.datetime(2026, 12, 16, 10, 0))
        pg = await ctx.new_page(); errs=[]
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        # yesterday's working day, worked out in the page
        await ctx.add_init_script("""if(location.href.includes('localhost')){
          const iso = d => d.toISOString().slice(0,10);
          const t = new Date(); let y = new Date(t); do { y.setDate(y.getDate()-1); } while([0,6].includes(y.getDay()));
          const Y = iso(y), W = new Date(y); W.setDate(W.getDate()-14);
          window.__DEMO__=true; localStorage.setItem('sitehub-installed','1');
          window.__SEED__={job:"Test Job",labour:[],startDate:iso(W),
            plant:[{id:"pl_1",job:"Test Job",item:"8t excavator",fleetNo:"EX1",type:"Excavator",owner:"Owned",onDate:iso(W),offDate:""},
                   {id:"pl_2",job:"Test Job",item:"Roller",fleetNo:"RL2",type:"Roller",owner:"Owned",onDate:iso(W),offDate:""}],
            records:[{id:"r0",form:"plantcheck",plantId:"pl_1",date:iso(W),job:"Test Job",status:"submitted",ref:"PC-1",submittedAt:1,data:{signature:{src:"x"}}},
                     {id:"r1",form:"plantcheck",plantId:"pl_1",date:Y,job:"Test Job",status:"submitted",ref:"PC-2",submittedAt:1,data:{signature:{src:"x"}}}]};
          window.__Y__=Y;
        }""")
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        Y = await pg.evaluate("window.__Y__")
        owed = lambda: pg.evaluate(f"dayOutstanding('{Y}').filter(x=>x.form==='plantcheck').map(x=>x.plantId)")
        check("Roller with no check yesterday is owed", "pl_2" in await owed(), await owed())
        await pg.evaluate("go('home',{date:todayISO()},'reset')"); await pg.wait_for_timeout(300)
        q = pg.locator(f'#app [data-plantuse="pl_2|{Y}|no"]')
        check("Today asks whether the roller was in use yesterday", await q.count()==1)
        check("Doesn't ask about the excavator that was checked", await pg.locator(f'#app [data-plantuse^="pl_1|{Y}"]').count()==0)
        await q.click(); await pg.wait_for_timeout(300)
        check("Answering No takes it off what's owed", "pl_2" not in await owed(), await owed())
        check("…and the question goes", await pg.locator(f'#app [data-plantuse^="pl_2|{Y}"]').count()==0)
        await pg.reload(); await pg.wait_for_timeout(2500)
        check("Still not owed after reopening the app", "pl_2" not in await owed())
        # a Yes keeps it owed
        await pg.evaluate(f"DB.plant.find(p=>p.id==='pl_2').notUsed=[]; save(); go('home',{{date:todayISO()}},'reset')"); await pg.wait_for_timeout(300)
        await pg.locator(f'#app [data-plantuse="pl_2|{Y}|yes"]').click(); await pg.wait_for_timeout(300)
        check("Answering Yes keeps the check owed", "pl_2" in await owed())
        check("…and doesn't ask again", await pg.locator(f'#app [data-plantuse^="pl_2|{Y}"]').count()==0)
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
