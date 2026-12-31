// Optional browser check. Uses a disposable browser context, user and database.
const {chromium} = require("playwright");
const {spawn, execFileSync} = require("node:child_process");
const {once} = require("node:events");
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const assert = require("node:assert/strict");
const {randomUUID} = require("node:crypto");

async function sidebarChecks(browser, url, password) {
    const measurements = [];
    async function signIn(page) {
        await page.goto(url);
        await page.fill("#username", "tester");
        await page.fill("#password", password);
        await page.click("#login-form button");
        await page.waitForFunction(() => session !== null);
    }
    const seed = await browser.newContext();
    let storageState;
    try {
        await signIn(await seed.newPage());
        storageState = await seed.storageState();
    } finally { await seed.close(); }
    for (const mode of ["baseline", "fetch", "htmx"]) {
        const context = await browser.newContext({storageState});
        try {
            const page = await context.newPage();
            let requests = 0;
            page.on("request", () => requests++);
            requests = 0;
            await page.goto(mode === "baseline" ? url : url + "/ui/studio?sidebar=" + mode);
            await page.waitForFunction(expected => sidebarMode === expected && session !== null && current !== null, mode);
            assert.equal(await page.locator("#chat-list button").count() > 0, true);
            const cold = await page.evaluate(() => ({
                bytes: [...performance.getEntriesByType("navigation"), ...performance.getEntriesByType("resource")]
                    .reduce((sum, entry) => sum + entry.transferSize, 0)
            }));
            cold.requests = requests;
            const warm = [];
            for (let i = 0; i < 15; i++) {
                const start = Date.now();
                const before = requests;
                await page.evaluate(() => refreshList());
                warm.push({ms: Date.now() - start, requests: requests - before});
            }
            const sorted = warm.map(sample => sample.ms).sort((a, b) => a - b);
            measurements.push({mode, cold, warm: {
                iterations: warm.length, requests: warm.reduce((sum, sample) => sum + sample.requests, 0),
                medianMs: sorted[Math.floor(sorted.length / 2)]
            }});
        } finally { await context.close(); }
    }
    console.log("Sidebar measurements", JSON.stringify(measurements));
    for (const mode of ["fetch", "htmx"]) {
        const context = await browser.newContext();
        try {
            const page = await context.newPage();
            const errors = [];
            page.on("pageerror", error => errors.push(String(error)));
            await signIn(page);
            await page.goto(url + "/ui/studio?sidebar=" + mode);
            await page.waitForFunction(() => session !== null);
            await page.click("#new-chat");
            await page.fill("#message", "Title <img src=x> 🌙");
            await page.click("#send");
            await page.waitForSelector(".assistant .message-status:empty", {state:"attached"});
            await page.waitForFunction(() => document.querySelector("#chat-title").textContent.includes("<img"));
            assert.equal(await page.locator("#chat-list img, .message-text img").count(), 0);
            const selected = page.locator("#chat-list button[aria-current=true]");
            const selectedId = await selected.getAttribute("data-chat-id");
            await selected.focus();
            await page.evaluate(() => refreshList());
            assert.equal(await selected.evaluate(node => node === document.activeElement), true);
            await page.click("#new-chat");
            await page.locator(`#chat-list button[data-chat-id="${selectedId}"]`).click();
            await page.waitForFunction(() => document.querySelector("#chat-title").textContent.includes("<img"));
            page.once("dialog", dialog => dialog.accept());
            await page.click("#delete-chat");
            await page.waitForFunction(() => document.querySelector("#chat-title").textContent === "New conversation");
            await page.fill("#message", "Stop and retry 🌙 ".repeat(30));
            await page.click("#send");
            await page.waitForSelector(".assistant .message-text:not(:empty)");
            const stoppedId = await page.evaluate(() => current);
            let other;
            if (mode === "fetch") {
                other = await context.newPage();
                await other.goto(url + "/ui/studio?sidebar=fetch");
                await other.waitForFunction(() => session !== null);
                await other.click("#new-chat");
                await other.fill("#message", "Independent reply ".repeat(25));
                await other.click("#send");
                await other.waitForSelector(".assistant .message-text:not(:empty)");
            }
            await page.click("#stop");
            await page.waitForFunction(() => document.querySelector(".assistant .message-status")?.textContent.toLowerCase() === "interrupted");
            if (other) {
                await other.waitForSelector(".assistant .message-status:empty", {state:"attached"});
                assert.ok((await other.textContent(".assistant .message-text")).includes("Independent reply"));
                await other.close();
            }
            await page.click("#new-chat");
            await page.locator(`#chat-list button[data-chat-id="${stoppedId}"]`).click();
            await page.waitForFunction(id => current === id && !active, stoppedId);
            await page.getByRole("button", {name:"Retry", exact:true}).click();
            try {
                await page.waitForSelector(".assistant .message-status:empty", {state:"attached", timeout:8000});
            } catch (error) {
                throw new Error("Retry failed: " + JSON.stringify(await page.evaluate(() => ({
                    current, active: Boolean(active), notice: byId("notice").textContent,
                    statuses: Array.from(document.querySelectorAll(".message-status"), node => node.textContent)
                }))) + " " + error);
            }
            if (mode === "htmx") {
                const history = await page.evaluate(() => localStorage.getItem("htmx-history-cache"));
                assert.ok(!history || !history.includes("Stop and retry"));
            }
            await page.route("**/ui/chats", route => route.abort("failed"));
            const failed = await page.evaluate(() => refreshList().then(() => false, () => true));
            assert.equal(failed, true);
            assert.ok(await page.locator("#chat-list button").count());
            await page.unroute("**/ui/chats");
            if (mode === "htmx") {
                const fallback = await context.newPage();
                await fallback.route("**/vendor/htmx-2.0.11/htmx.min.js", route => route.abort("failed"));
                await fallback.goto(url + "/ui/studio?sidebar=htmx");
                await fallback.waitForFunction(() => session !== null);
                assert.equal(await fallback.evaluate(() => Boolean(window.htmx)), false);
                await fallback.evaluate(() => refreshList());
                await fallback.close();
            }
            let release, intercepted;
            const ready = new Promise(resolve => intercepted = resolve);
            const gate = new Promise(resolve => release = resolve);
            await page.route("**/ui/chats", async route => {
                const response = await route.fetch();
                intercepted();
                await gate;
                await route.fulfill({response});
            });
            await page.evaluate(() => { void refreshList().catch(report); });
            await ready;
            await page.click("#logout");
            await page.waitForSelector("#login-screen");
            release();
            await page.waitForTimeout(100);
            assert.equal(await page.locator("#chat-list button").count(), 0);
            assert.equal(await page.locator(".message").count(), 0);
            assert.deepEqual(errors, []);
        } finally { await context.close(); }
    }
}

async function studioSidebarChecks(browser, root, lua, password) {
    const db = path.join(root, "studio.db");
    const services = [];
    const env = {...process.env, WEB_CHAT_SIDEBAR_TRIAL: "1", WEB_STUDIO_FIXTURE_MODE: "1"};
    delete env.WEB_STUDIO_DURABLE_CONFIG;
    execFileSync(lua, ["bootstrap.lua", "examples/chat/account.lua", db, "tester"], {input: password + "\n"});
    const listen = async (file, args, name) => {
        const stop = path.join(root, name + "-stop");
        const child = spawn(lua, ["bootstrap.lua", file, ...args, stop], {env, stdio: ["ignore", "pipe", "inherit"]});
        services.push({child, stop});
        let output = "";
        for await (const chunk of child.stdout) {
            output += chunk;
            const match = output.match(/127\.0\.0\.1:(\d+)/);
            if (match) return match[1];
        }
        throw new Error(name + " stopped before opening its listener");
    };
    let context;
    try {
        const model = await listen("examples/studio/model_service_server.lua", ["0"], "model");
        const port = await listen("examples/studio/server.lua", [db, "0", model], "studio");
        const origin = "http://127.0.0.1:" + port;
        context = await browser.newContext({viewport: {width: 1280, height: 800}});
        const page = await context.newPage();
        page.setDefaultTimeout(8000);
        const failures = [];
        page.on("pageerror", error => failures.push(String(error)));
        await page.goto(origin);
        await page.fill("#username", "tester");
        await page.fill("#password", password);
        await page.click("#login-form button");
        await page.waitForFunction(() => session?.mode === "studio" && modelPicker.options.length === 2);
        const [first, second] = await page.evaluate(async () => {
            const create = async () => (await (await post("/api/chats", {model: "remote-chat"})).json()).id;
            return [await create(), await create()];
        });
        await page.evaluate(id => openChat(id), first);
        await page.fill("#message", "Studio sidebar history");
        await page.click("#send");
        await page.waitForFunction(() => !active &&
            document.querySelector(".assistant .message-text")?.textContent === "Hello from remote");

        const choose = async alias => {
            await page.selectOption("#chat-model", alias);
            await page.waitForFunction(value => !modelSave && currentModel === value && modelPicker.value === value, alias);
        };
        for (const mode of ["baseline", "fetch", "htmx"]) {
            await page.goto(mode === "baseline" ? origin : origin + "/ui/studio?sidebar=" + mode);
            await page.waitForFunction(expected => sidebarMode === expected && current && modelPicker.options.length === 2, mode);
            await page.evaluate(id => openChat(id), first);
            assert.equal(await page.inputValue("#chat-model"), "remote-chat");
            await choose("local-chat");
            await page.evaluate(() => refreshList());
            assert.equal(await page.inputValue("#chat-model"), "local-chat");
            await page.evaluate(id => openChat(id), first);
            assert.equal(await page.inputValue("#chat-model"), "local-chat");
            assert.equal(await page.textContent(".assistant .message-text"), "Hello from remote");
            await choose("remote-chat");
            await page.locator("#studio-jobs").waitFor();
            const jobs = await page.request.get(origin + "/studio/jobs");
            assert.equal(jobs.status(), 200);
            assert.match(await jobs.text(), /Model jobs/);
        }

        await page.setViewportSize({width: 390, height: 844});
        assert.ok(await page.evaluate(() => {
            const actions = byId("studio-actions").getBoundingClientRect();
            const theme = document.querySelector(".themes").getBoundingClientRect();
            return document.documentElement.scrollWidth <= innerWidth && actions.right <= innerWidth &&
                actions.top >= theme.bottom && actions.height > 0;
        }), "Studio controls must fit below the theme controls at 390 px");
        await page.locator("#chat-model").waitFor();
        await page.locator("#studio-jobs").waitFor();

        const delayModelSave = async (id, action) => {
            const pattern = "**/api/chats/" + id + "/model";
            let arrived, release, timeout, completed;
            const ready = new Promise(resolve => { arrived = resolve; });
            const gate = new Promise(resolve => { release = resolve; });
            await page.route(pattern, route => {
                completed = (async () => {
                    const result = await route.fetch();
                    arrived();
                    await gate;
                    await route.fulfill({response: result});
                })().catch(error => error);
                return completed;
            });
            try {
                const deadline = new Promise((_, reject) => {
                    timeout = setTimeout(() => reject(new Error("Model change did not reach the server")), 8000);
                });
                await Promise.all([Promise.race([ready, deadline]), page.selectOption("#chat-model", "local-chat")]);
                await action();
            } finally {
                clearTimeout(timeout);
                release();
                const routeError = await completed;
                await page.unroute(pattern);
                if (routeError) throw routeError;
            }
        };
        await delayModelSave(first, () => page.evaluate(id => openChat(id), second));
        await page.waitForFunction(() => !modelSave);
        assert.equal(await page.inputValue("#chat-model"), "remote-chat", "late change must not replace the active model");
        await delayModelSave(second, async () => {
            await page.click("#menu");
            await page.click("#logout");
            await page.waitForSelector("#login-screen");
        });
        assert.equal(await page.locator("#chat-model option").count(), 0);
        assert.deepEqual(failures, []);
        console.log("Chrome Studio model picker and Jobs passed in JSON, Fetch, and HTMX, including 390 px and stale changes");
    } finally {
        if (context) await context.close();
        for (const {child, stop} of services.reverse()) {
            fs.writeFileSync(stop, "");
            if (child.exitCode === null) await once(child, "exit");
        }
    }
}

(async () => {
    const root = fs.mkdtempSync(path.join(os.tmpdir(),"winlua-browser-"));
    const db = path.join(root,"test.db"), stop = path.join(root,"stop");
    const password = randomUUID();
    const lua = process.env.WEB_LUA || "lua";
    execFileSync(lua, ["bootstrap.lua", "examples/chat/account.lua", db, "tester"], {input:password+"\n"});
    const child = spawn(lua, ["bootstrap.lua","examples/chat/server.lua","fake",db,"0",stop],
        {stdio:["ignore","pipe","inherit"],env:{...process.env, WEB_CHAT_SIDEBAR_TRIAL:"1"}});
    let browser;
    try {
        const [ready] = await once(child.stdout,"data");
        const url = ready.toString().match(/http:\/\/127\.0\.0\.1:\d+/)[0];
        browser = await chromium.launch({channel:"chrome",headless:true});
        const page = await browser.newPage({viewport:{width:1280,height:800}});
        const failures = [];
        page.on("pageerror", error=>failures.push(String(error)));
        page.setDefaultTimeout(6000);
        await page.goto(url);
        const theme = choice => page.locator(`button[data-theme-choice="${choice}"]:visible`).first();
        const expectTheme = mode => page.waitForFunction(
            expected => document.documentElement.dataset.theme === expected, mode);
        await page.emulateMedia({colorScheme:"light"});
        await theme("system").click();
        await expectTheme("light");
        await page.emulateMedia({colorScheme:"dark"});
        await expectTheme("dark");
        await theme("light").click();
        await expectTheme("light");
        assert.equal(await page.evaluate(()=>localStorage.getItem("winlua.theme")), "light");
        await page.reload();
        await expectTheme("light");
        await theme("dark").click();
        await expectTheme("dark");
        await page.emulateMedia({colorScheme:"light"});
        await expectTheme("dark");
        await theme("system").click();
        await expectTheme("light");
        await page.fill("#username","tester");
        await page.fill("#password",password);
        await page.click("#login-form button");
        await page.waitForFunction(() => session !== null);
        for (const mode of ["fetch", "htmx"]) {
            const requests = [];
            const record = request => requests.push(new URL(request.url()).pathname);
            page.on("request", record);
            await page.goto(url + "/ui/studio?sidebar=" + mode);
            await page.waitForFunction(() => session !== null);
            assert.equal(await page.textContent("#chat-list .footnote"), "No saved conversations yet.");
            assert.equal(requests.filter(path => path === "/ui/chats" || path === "/api/chats").length, 0);
            page.off("request", record);
        }
        await page.goto(url);
        await page.waitForFunction(() => session !== null);
        await page.locator(".starter").first().click();
        assert.ok((await page.inputValue("#message")).trim());
        assert.equal(await page.locator(".message").count(), 0, "starter must not send");
        await page.fill("#message", "first");
        await page.press("#message", "Shift+Enter");
        assert.equal(await page.inputValue("#message"), "first\n");
        await page.fill("#message","Hi <strong>there</strong> 🌙");
        await page.press("#message", "Enter");
        await page.waitForSelector(".assistant .message-status:empty",{state:"attached"});
        assert.equal(await page.textContent(".assistant .message-text"), "Turn 1 · Hi <strong>there</strong> 🌙");
        assert.equal(await page.locator(".message-text strong").count(),0);
        await page.reload();
        await page.waitForSelector(".assistant");
        await page.fill("#message","Check stop ".repeat(50));
        await page.click("#send");
        await page.waitForSelector(".assistant:last-child .message-text:not(:empty)");
        await page.click("#stop");
        await page.waitForFunction(()=>document.querySelector(".assistant:last-child .message-status").textContent.toLowerCase()==="interrupted");
        await page.click("#new-chat");
        await page.setViewportSize({width:390,height:844});
        await page.fill("#message","new chat");
        await page.click("#send");
        await page.waitForSelector(".assistant .message-status:empty",{state:"attached"});
        assert.equal(await page.textContent(".assistant .message-text"),"Turn 1 · new chat");
        assert.ok(await page.evaluate(()=>document.documentElement.scrollWidth<=innerWidth));
        await page.click("#menu");
        await page.press("body", "Escape");
        await page.waitForFunction(()=>document.querySelector("#menu").getAttribute("aria-expanded")==="false");
        await page.click("#menu");
        await page.click("#logout");
        await page.waitForSelector("#login-screen");
        assert.equal(await page.locator(".message").count(),0);
        assert.deepEqual(failures,[]);
        console.log("Chrome themes, composer, login, UTF-8 stream, reload, stop, phone drawer and logout passed");
        await sidebarChecks(browser, url, password);
        await studioSidebarChecks(browser, root, lua, password);
    } finally {
        if (browser) await browser.close();
        fs.writeFileSync(stop,"");
        if (child.exitCode===null) await once(child,"exit");
        fs.rmSync(root,{recursive:true,force:true});
    }
})().catch(e=>{ console.error(e); process.exitCode=1; });
