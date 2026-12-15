import asyncio, json
from playwright.async_api import async_playwright
PH = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
SEED = {"job":"Test Job","records":[],"labour":[],
 "plant":[{"id":"pl_1","job":"Test Job","item":"8t excavator","fleetNo":"EX1","type":"Excavator","owner":"Owned","onDate":"2026-12-01","offDate":""},
          {"id":"pl_2","job":"Test Job","item":"3t dumper","fleetNo":"DP4","type":"Dumper","owner":"Hired","hireCompany":"Speedy","hireRef":"H123","onDate":"2026-12-01","offDate":""},
          {"id":"pl_3","job":"Test Job","item":"Roller","fleetNo":"RL2","type":"Roller","owner":"Owned","onDate":"2026-12-01","offDate":""}],
 "defects":[{"id":"d1","plantId":"pl_1","job":"Test Job","key":"row1","item":"Defect 1","description":"Hydraulic leak on boom ram","status":"open","date":"2026-12-12","reportedAt":1797100000000,"reportedBy":"Ben Hesketh","checkRef":"PC-014","photos":[{"src":PH,"takenAt":1797100000000}]},
            {"id":"d2","plantId":"pl_1","job":"Test Job","key":"row2","item":"Defect 2","description":"Cracked mirror","status":"open","date":"2026-12-14","reportedAt":1797270000000,"reportedBy":"Ben Hesketh","photos":[]},
            {"id":"d3","plantId":"pl_2","job":"Test Job","key":"row1","item":"Defect 1","description":"Seat belt frayed","status":"open","date":"2026-12-15","reportedAt":1797330000000,"reportedBy":"Mark Poole","photos":[]},
            {"id":"d4","plantId":"pl_3","job":"Test Job","key":"row1","item":"Defect 1","description":"Fixed already","status":"closed","date":"2026-12-10","reportedAt":1796900000000,"photos":[]}]}
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True)
        await ctx.add_init_script("if(location.href.includes('localhost')){window.__DEMO__=true;window.__SEED__=" + json.dumps(SEED) + ";localStorage.setItem('sitehub-installed','1');}")
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        pg = await ctx.new_page(); errs=[]
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        await pg.evaluate("go('plant',undefined,'reset')"); await pg.wait_for_timeout(300)
        btn = pg.locator("#app [data-alldefects]")
        check("Defects report button on Plant", await btn.count()==1, await btn.inner_text() if await btn.count() else "")
        await btn.click(); await pg.wait_for_timeout(500)
        t = await pg.locator("#sheet").inner_text()
        check("Lists both machines with open defects", "EX1" in t and "DP4" in t)
        check("Leaves out a machine whose defects are fixed", "RL2" not in t)
        check("Shows defect, reporter and date", "Hydraulic leak" in t and "Ben Hesketh" in t and "Seat belt frayed" in t)
        check("Hire company and ref on hired kit", "Speedy" in t and "H123" in t)
        check("Photo included", await pg.locator("#sheet img").count() >= 2)
        check("Summary + a page per machine", await pg.locator("#sheet .pk-page").count()==3)
        await pg.screenshot(path="/tmp/defrep.png", full_page=False)
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
