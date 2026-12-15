import asyncio, json
from playwright.async_api import async_playwright
SIG = "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg=="
SEED = {"job":"Test Job","labour":[],
 "plant":[{"id":"pl_1","job":"Test Job","item":"8t excavator","fleetNo":"EX1","type":"Excavator","owner":"Owned","onDate":"2026-12-01","offDate":""}],
 "records":[{"id":f"rc{i}","form":"plantcheck","plantId":"pl_1","date":d,"job":"Test Job","status":"submitted","ref":f"PC-{i}","by":"Sam McMurray","submittedAt":1797200000000+i*86400000,"data":{"signature":{"src":SIG},"safe":True}} for i,d in enumerate(["2026-12-14","2026-12-15"])]}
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
        for name, js in [("weekly plant sheet","printWeeklyPlantSheet('pl_1','2026-12-14')"), ("single plant check","printRecord('rc1')")]:
            await pg.evaluate(js); await pg.wait_for_timeout(400)
            res = await pg.evaluate("""() => {
              const st = printStage(); const box = document.createElement('div'); box.className='sheet printpdf';
              box.style.cssText='width:'+PRINT_W+'px'; box.innerHTML = document.getElementById('sheet').innerHTML; st.appendChild(box);
              const holder = document.createElement('div'); holder.className='sheet printpdf'; holder.style.cssText='width:'+PRINT_W+'px'; st.appendChild(holder);
              const srcRows = box.querySelectorAll('tr').length;
              const forms=[...box.querySelectorAll('.pk-page')]; const pages=[];
              if(forms.length) forms.forEach(f=>pages.push(...printPaginate(f, holder))); else pages.push(...printPaginate(box, holder));
              const out = pages.map(pg => ({ h: pg.scrollHeight,
                 tables: [...pg.querySelectorAll('table')].map(t => ({ first: t.rows[0] ? [...t.rows[0].cells].every(c=>c.tagName==='TH') : null, n: t.rows.length })) }));
              const rowsAfter = pages.reduce((n,pg)=>n+pg.querySelectorAll('tr').length,0);
              // stack the pages to look at
              st.style.left='0'; st.style.zIndex='999'; st.style.background='#888'; box.remove();
              pages.forEach(pg=>{ pg.style.outline='3px solid red'; pg.style.marginBottom='30px'; pg.style.height=PRINT_H+'px'; pg.style.background='#fff'; });
              return { n: pages.length, out, srcRows, rowsAfter, H: PRINT_H };
            }""")
            check(f"{name}: laid out on {res['n']} page(s), none taller than A4", all(o['h'] <= res['H']+2 for o in res['out']), [o['h'] for o in res['out']])
            cont = [t for o in res['out'][1:] for t in o['tables'][:1]]
            check(f"{name}: a table carried onto the next page starts with its header row", all(t['first'] or t['n']==1 for t in cont) if cont else True, cont)
            check(f"{name}: no rows lost", res['rowsAfter'] >= res['srcRows'], (res['srcRows'], res['rowsAfter']))
            await pg.set_viewport_size({"width":720,"height":1100})
            await pg.screenshot(path=f"/tmp/pdf_{name.replace(' ','_')}.png", full_page=True)
            await pg.set_viewport_size({"width":390,"height":844})
            await pg.evaluate("printStage(); document.getElementById('printStage').style.cssText='position:fixed;left:-10000px;top:0;width:'+PRINT_W+'px;pointer-events:none;z-index:-1'; document.getElementById('sheetwrap').classList.remove('open')")
        # the real thing end to end
        await pg.evaluate("printWeeklyPlantSheet('pl_1','2026-12-14')"); await pg.wait_for_timeout(300)
        try:
            shots = await pg.evaluate("printPages(document.getElementById('sheet')).then(s=>s.map(x=>[x.w,x.h]))")
            check("PDF pictures made for every page", len(shots)>=1, shots)
        except Exception as e:
            check("PDF pictures made (needs html-to-image)", False, str(e)[:120])
        print("errors:", errs[:5])
        await b.close()
asyncio.run(main())
