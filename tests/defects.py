import asyncio, json
from playwright.async_api import async_playwright
SEED = {"job":"Test Job","records":[],"plant":[{"id":"pl_1","job":"Test Job","item":"8t excavator","fleetNo":"EX1","type":"Excavator","owner":"Owned","onDate":"2026-12-01","offDate":""}],"labour":[]}
SIG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
def check(n, ok, d=""): print(("PASS " if ok else "FAIL ")+n+("  — "+str(d) if d!="" else ""))
FILL = open("tests/sign.py").read().split('FILL = """')[1].split('"""')[0]
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        ctx = await b.new_context(viewport={"width":390,"height":844}, is_mobile=True, has_touch=True)
        await ctx.add_init_script("if(location.href.includes('localhost')){window.__DEMO__=true;window.__SEED__=" + json.dumps(SEED) + ";localStorage.setItem('sitehub-installed','1');}")
        await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
        pg = await ctx.new_page(); errs=[]
        pg.on("pageerror", lambda e: errs.append(str(e)))
        await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
        # day 1: check with a defect, yesterday
        await pg.evaluate("startForm(addDays(todayISO(),-1),'plantcheck','pl_1')"); await pg.wait_for_timeout(300)
        await pg.evaluate("setVal('anyDefects', true); setVal('defects',[{description:'Hydraulic leak on boom ram', photos:[]}])")
        left = await pg.evaluate(FILL, SIG)
        await pg.evaluate("render()")
        btn = pg.locator("#app [data-submit]")
        await btn.dispatch_event("click")
        try: await btn.dispatch_event("click", timeout=400)
        except Exception: pass
        await pg.wait_for_timeout(500)
        dfs = await pg.evaluate("(DB.defects||[]).map(d=>({id:d.id,st:d.status,desc:d.description,job:d.job,plant:d.plantId}))")
        check("Defect saved once from a double-tapped submit", len(dfs)==1, dfs)
        check("Defect keeps description, plant and job", dfs and dfs[0]["desc"].startswith("Hydraulic") and dfs[0]["plant"]=="pl_1" and dfs[0]["job"]=="Test Job", dfs)
        await pg.evaluate("go('home',undefined,'reset')"); await pg.wait_for_timeout(300)
        home = await pg.locator("#app").inner_text()
        check("Defect shows on the Today screen", "defect" in home.lower(), [l for l in home.split("\n") if "efect" in l][:3])
        await pg.evaluate("go('project',undefined,'reset')"); await pg.wait_for_timeout(300)
        proj = await pg.locator("#app").inner_text()
        check("Defect shows on the Project screen", "defect" in proj.lower(), [l for l in proj.split("\n") if "efect" in l][:3])
        dot = await pg.evaluate("projectAlerts().defects"); check("Project tab alert counts it", dot==1, dot)
        await pg.evaluate("defectsReconcile(); defectsReconcile()")
        check("Re-sync doesn't duplicate it", await pg.evaluate("DB.defects.length")==1)
        # day 2: fixed
        did = dfs[0]["id"]
        await pg.evaluate("startForm(todayISO(),'plantcheck','pl_1')"); await pg.wait_for_timeout(300)
        await pg.evaluate(f"setVal('fx_{did}', true); setVal('anyDefects', false)")
        left = await pg.evaluate(FILL, SIG)
        await pg.evaluate("render()"); await pg.locator("#app [data-submit]").dispatch_event("click"); await pg.wait_for_timeout(500)
        st = await pg.evaluate(f"(DB.defects.find(d=>d.id==='{did}')||{{}}).status")
        # the check only reports it fixed; a site or project manager signs it off
        check("'Has this been fixed?' Yes reports it fixed but leaves it open", st=="open" and await pg.evaluate(f"!!DB.defects.find(d=>d.id==='{did}').fixReported"), st)
        check("Reported-fixed defect still counts as outstanding", await pg.evaluate("projectAlerts().defects")==1)
        await pg.evaluate("defectsReconcile()")
        await pg.evaluate(f"go('defect',{{id:'{did}'}})"); await pg.wait_for_timeout(300)
        check("Defect page says who reported it fixed", "Reported fixed" in await pg.locator("#app").inner_text())
        await pg.locator("[data-stillthere]").click(); await pg.wait_for_timeout(200)
        await pg.locator(".scrim button", has_text="Still there").last.click(); await pg.wait_for_timeout(300)
        await pg.evaluate("defectsReconcile(); defectsReconcile()")
        check("'It's still there' isn't undone by the same check", await pg.evaluate(f"!DB.defects.find(d=>d.id==='{did}').fixReported"))
        await pg.evaluate(f"go('defect',{{id:'{did}'}})"); await pg.wait_for_timeout(200)
        await pg.locator("[data-fixstart]").click(); await pg.wait_for_timeout(200)
        await pg.locator("[data-fixnote]").fill("Hose replaced"); await pg.locator("[data-fixsave]").click(); await pg.wait_for_timeout(400)
        check("Signing it off closes it", await pg.evaluate(f"(DB.defects.find(d=>d.id==='{did}')||{{}}).status")=="closed")
        check("Closed defect leaves the outstanding count", await pg.evaluate("projectAlerts().defects")==0)
        check("Closed defect kept in history", await pg.evaluate("closedDefects('pl_1').length")==1)
        await pg.reload(); await pg.wait_for_timeout(2500)
        check("Still closed after refresh", await pg.evaluate(f"(DB.defects.find(d=>d.id==='{did}')||{{}}).status")=="closed")
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
