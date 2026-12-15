import asyncio, json
from playwright.async_api import async_playwright
SEED = json.load(open("tests/seed.json"))
VIEWS = ["home","project","list","plant","labour","lifting","tools","rams","plan","deliveries","delays","pack","scans","timesheet","vos","leave","photos","outstanding","settings","team","job","deltotals","planthistory","defect","record","item","delivery","vo","jobs","newjob"]
OPTS = {"record":{"id":"rec_1"},"planthistory":{"plantId":"pl_1"},"defect":{"id":"df_x"},"item":{"kind":"plant","id":"pl_1"},"vo":{"id":"vo_1"},"delivery":{"id":"dl_1"}}
async def main():
    async with async_playwright() as p:
        b = await p.chromium.launch()
        for vp,name in [({"width":390,"height":844},"phone"),({"width":1280,"height":900},"desktop")]:
            ctx = await b.new_context(viewport=vp)
            await ctx.add_init_script("if(location.href.includes('localhost')){window.__DEMO__=true;window.__SEED__=" + json.dumps(SEED) + ";localStorage.setItem('sitehub-installed','1');}")
            await ctx.route("**/*", lambda r: r.continue_() if "localhost" in r.request.url else r.abort())
            pg = await ctx.new_page(); errs=[]
            pg.on("pageerror", lambda e: errs.append(str(e)))
            await pg.goto("http://localhost:8765/index.html"); await pg.wait_for_timeout(2500)
            bad=[]
            for v in VIEWS:
                errs.clear()
                try:
                    await pg.evaluate(f"go({json.dumps(v)}, {json.dumps(OPTS.get(v))}, 'reset')"); await pg.wait_for_timeout(250)
                except Exception as e: bad.append((v,"throw",str(e)[:120])); continue
                actual = await pg.evaluate("view.name")
                txt = (await pg.locator("#app").inner_text()).strip()
                ow = await pg.evaluate("document.documentElement.scrollWidth > window.innerWidth + 2")
                if errs: bad.append((v,"error",errs[0][:140]))
                if len(txt) < 20: bad.append((v,"blank",txt[:60]))
                if ow: bad.append((v,"overflows sideways",""))
                # every data-go link on the screen leads somewhere that renders
                targets = await pg.evaluate("[...document.querySelectorAll('#app [data-go]')].map(e=>e.dataset.go)")
                for t in sorted(set(targets)):
                    errs.clear()
                    try:
                        await pg.evaluate(f"go({json.dumps(t)})"); await pg.wait_for_timeout(120)
                        if errs: bad.append((v,"link→"+t,errs[0][:120]))
                        tt = (await pg.locator("#app").inner_text()).strip()
                        if len(tt)<20: bad.append((v,"link→"+t+" blank",""))
                    except Exception as e: bad.append((v,"link→"+t,str(e)[:100]))
                    await pg.evaluate(f"go({json.dumps(v)}, {json.dumps(OPTS.get(v))}, 'reset')"); await pg.wait_for_timeout(80)
            print(name, "views checked:", len(VIEWS))
            for x in bad: print("  ", x)
            await ctx.close()
        await b.close()
asyncio.run(main())
