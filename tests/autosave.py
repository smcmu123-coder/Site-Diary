import asyncio, json
from playwright.async_api import async_playwright
SEED = {"job":"Test Job","records":[],"plant":[],"labour":[]}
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
        drafts = "DB.records.filter(r=>r.form==='briefing' && r.status!=='submitted').length"
        # opened and left untouched: nothing saved
        await pg.evaluate("startForm(todayISO(),'briefing')"); await pg.wait_for_timeout(300)
        await pg.locator('#app .top .chip').first.click(); await pg.wait_for_timeout(300)
        check("Opening a form and backing out without touching it saves nothing", await pg.evaluate(drafts)==0)
        # started: back saves it
        await pg.evaluate("startForm(todayISO(),'briefing')"); await pg.wait_for_timeout(300)
        fid = await pg.evaluate("getField && (sectionsFor('briefing').flatMap(s=>s.fields).find(f=>f.type==='textarea'||f.type==='text')||{}).id")
        initial = await pg.locator(f'#app [data-f="{fid}"]').first.input_value()
        await pg.locator(f'#app [data-f="{fid}"]').first.fill("Halfway through")
        check("No 'Save draft and close' button", await pg.locator("#app [data-draft]").count()==0)
        check("⋯ options button top right", await pg.locator("#app [data-formmenu]").count()==1)
        await pg.locator('#app .top .chip').first.click(); await pg.wait_for_timeout(300)
        check("Back saves the started form as a draft", await pg.evaluate(drafts)==1)
        home = await pg.locator("#app").inner_text()
        check("It shows as Started on Today", "Started" in home)
        # reopen keeps answers
        await pg.evaluate("startForm(todayISO(),'briefing')"); await pg.wait_for_timeout(300)
        v = await pg.locator(f'#app [data-f="{fid}"]').first.input_value()
        check("Reopening keeps what was entered", v=="Halfway through", v)
        # phone back also saves
        await pg.locator(f'#app [data-f="{fid}"]').first.fill("Changed again")
        await pg.go_back(); await pg.wait_for_timeout(400)
        val = await pg.evaluate(f"(DB.records.find(r=>r.form==='briefing')||{{data:{{}}}}).data['{fid}']")
        check("Phone back saves too", val=="Changed again", val)
        # menu: clear form
        await pg.evaluate("startForm(todayISO(),'briefing')"); await pg.wait_for_timeout(300)
        await pg.locator("#app [data-formmenu]").click(); await pg.wait_for_timeout(200)
        await pg.locator('.dlg [data-fm="clear"]').click(); await pg.wait_for_timeout(200)
        await pg.locator('.dlg [data-yes]').click(); await pg.wait_for_timeout(400)
        v = await pg.locator(f'#app [data-f="{fid}"]').first.input_value()
        check("Clear form puts it back to a fresh form", v==initial, v)
        check("Clear form removes the draft", await pg.evaluate(drafts)==0)
        check("Still on the form after clearing", await pg.evaluate("view.name")=="form")
        # reload persists draft
        await pg.locator(f'#app [data-f="{fid}"]').first.fill("Before refresh")
        await pg.evaluate("go('home')"); await pg.reload(); await pg.wait_for_timeout(2500)
        check("Draft survives closing and reopening the app", await pg.evaluate(drafts)==1)
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
