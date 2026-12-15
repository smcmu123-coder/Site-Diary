import asyncio, json
from playwright.async_api import async_playwright
T = "2026-12-15"
SEED = {"job":"Test Job","records":[
  {"id":"rec_1","form":"diary","date":"2026-12-14","job":"Test Job","status":"submitted","ref":"SD-001","data":{"weather":"Dry","tasks":[]},"submittedAt":1},
  {"id":"rec_2","form":"toolboxtalk","date":"2026-12-14","job":"Test Job","status":"submitted","ref":"TBT-001","data":{},"submittedAt":1}
 ],"plant":[{"id":"pl_1","job":"Test Job","item":"8t excavator","fleetNo":"EX1","type":"Excavator","owner":"Owned","onDate":"2026-12-01","offDate":""}],
 "labour":[]}
res=[]
def check(name, ok, detail=""):
    res.append((name, ok, detail)); print(("PASS " if ok else "FAIL ")+name+("  — "+detail if detail else ""))
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, user_agent="Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0 Mobile Safari/537.36", has_touch=True, is_mobile=True)
        await ctx.add_init_script("window.__DEMO__=true;window.__SEED__=" + json.dumps(SEED) + ";localStorage.setItem('sitehub-installed','1');")
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        pg = await ctx.new_page()
        errs=[]
        pg.on("pageerror", lambda e: errs.append("PAGEERROR: "+str(e)))
        await pg.goto("http://localhost:8765/index.html")
        await pg.wait_for_timeout(2500)
        vn = lambda: pg.evaluate("view.name")
        async def click_go(target):
            await pg.locator(f'#app [data-go="{target}"]').first.click(); await pg.wait_for_timeout(300)
        async def back_chip():
            await pg.locator('#app .top .chip').first.click(); await pg.wait_for_timeout(300)
        async def device_back():
            await pg.go_back(); await pg.wait_for_timeout(400)
        # 1 Home -> list -> record -> back -> list
        await click_go("list"); check("Home → All records opens list", await vn()=="list")
        await pg.evaluate("go('record',{id:'rec_1'})"); await pg.wait_for_timeout(300)
        check("record opens", await vn()=="record")
        await back_chip(); check("Back from record → list (was Home before)", await vn()=="list", await vn())
        lbl = await pg.locator('#app .top .chip').first.inner_text()
        await back_chip(); check("Back from list → Home (list chip says Project)", await vn()=="home", f"{await vn()} label={lbl!r}")
        # 2 device back
        await click_go("list"); await pg.evaluate("go('record',{id:'rec_1'})"); await pg.wait_for_timeout(300)
        await device_back(); check("Device back: record → list", await vn()=="list", await vn())
        await device_back(); check("Device back: list → home", await vn()=="home", await vn())
        # 3 tabs reset history
        await pg.locator('#navpill [data-nav="project"]').click(); await pg.wait_for_timeout(300)
        await click_go("plant"); check("Project → Plant", await vn()=="plant", await vn())
        await back_chip(); check("Back from Plant → Project", await vn()=="project", await vn())
        await click_go("plant")
        await pg.locator('#navpill [data-nav="home"]').click(); await pg.wait_for_timeout(300)
        check("Today tab → Home", await vn()=="home")
        st = await pg.evaluate("navStack.length"); check("Tab press clears history", st==0, f"stack={st}")
        # 4 form cancel returns where opened
        await pg.locator('#navpill [data-nav="project"]').click(); await pg.wait_for_timeout(300)
        await click_go("list"); 
        await pg.evaluate("startForm && startForm('toolboxtalk')"); await pg.wait_for_timeout(400)
        check("Form opened from list", await vn()=="form", await vn())
        await back_chip(); check("Form back → list (where it was opened)", await vn()=="list", await vn())
        # 5 home deliberately
        await pg.evaluate("go('record',{id:'rec_2'})"); await pg.wait_for_timeout(200)
        await pg.locator('#navpill [data-nav="home"]').click(); await pg.wait_for_timeout(300)
        await device_back()
        u = pg.url
        check("Device back on Home with no history leaves the app (no other module)", "index.html" not in u, u)
        # 6 direct open with no history → fallback
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2000)
        await pg.evaluate("go('record',{id:'rec_1'},'reset')"); await pg.wait_for_timeout(300)
        await back_chip(); check("No history: record back → its fallback (Home)", await vn()=="home", await vn())
        await pg.evaluate("go('pack',undefined,'reset')"); await pg.wait_for_timeout(300)
        await back_chip(); check("No history: pack back → Project", await vn()=="project", await vn())
        print("errors:", errs[:10])
        await b.close()
asyncio.run(main())
