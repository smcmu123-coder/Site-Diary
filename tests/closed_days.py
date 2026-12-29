"""Bank holidays and days the site is closed aren't chased as missed forms."""
import asyncio, datetime
from playwright.async_api import async_playwright
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch(); ctx = await b.new_context(viewport={"width":390,"height":844})
        await ctx.clock.set_fixed_time(datetime.datetime(2027, 1, 5, 10, 0))
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        await ctx.add_init_script("""if(location.href.includes('localhost')){ window.__DEMO__=true; localStorage.setItem('sitehub-installed','1');
          window.__SEED__={job:"Test Job",labour:[],plant:[{id:"pl_1",job:"Test Job",item:"Roller",type:"Roller",owner:"Owned",onDate:"2026-12-01",offDate:"2026-12-10"}],startDate:"2026-12-16",records:[]}; }""")
        pg = await ctx.new_page(); errs=[]; pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        missed = lambda: pg.evaluate("missedDays().map(d=>d.date)")
        for y, want in {2026:["2026-01-01","2026-04-03","2026-04-06","2026-05-04","2026-05-25","2026-08-31","2026-12-25","2026-12-28"],
                        2027:["2027-01-01","2027-03-26","2027-03-29","2027-05-03","2027-05-31","2027-08-30","2027-12-27","2027-12-28"]}.items():
            got = await pg.evaluate("y=>{const o=[];for(let d=y+'-01-01';d<=y+'-12-31';d=addDays(d,1))if(bankHoliday(d))o.push(d);return o}", y)
            check(f"Bank holidays in {y}", got == want, got if got != want else "")
        m = await missed()
        check("Christmas, Boxing Day and New Year aren't chased", not {"2026-12-25","2026-12-28","2027-01-01"} & set(m))
        check("Ordinary days still are", "2026-12-21" in m and "2027-01-04" in m)
        await pg.evaluate("go('job',undefined,'reset')"); await pg.wait_for_timeout(300)
        await pg.fill("[data-closefrom]", "2026-12-21"); await pg.fill("[data-closeto]", "2027-01-01"); await pg.locator("[data-closeadd]").click(); await pg.wait_for_timeout(300)
        m = await missed()
        check("Closed days stop being chased", not [d for d in m if "2026-12-21" <= d <= "2027-01-01"] and "2026-12-18" in m, m)
        check("A weekly form due on a bank holiday moves to the next working day", await pg.evaluate("weeklyDateFor('toolboxtalk','2027-05-03')") == "2027-05-04")
        await pg.reload(); await pg.wait_for_timeout(2500)
        check("Still set after reopening", await pg.evaluate("(jobInfo().closed||[]).length") == 1)
        await pg.evaluate("go('job',undefined,'reset')"); await pg.wait_for_timeout(300); await pg.locator("[data-closerm]").click(); await pg.wait_for_timeout(300)
        check("Removing them brings the days back", "2026-12-21" in await missed())
        print("errors:", errs[:5]); await b.close()
asyncio.run(main())
