"use strict";
const element = id => document.getElementById(id);
const show = value => { element("status").textContent = typeof value === "string" ? value : JSON.stringify(value, null, 2); };
const segment = value => {
    if (!/^[A-Za-z0-9][A-Za-z0-9_.-]{0,95}$/.test(value)) throw Error("Invalid identifier");
    return value;
};
const digest = async bytes => Array.from(new Uint8Array(await crypto.subtle.digest("SHA-256", bytes)),
    b => b.toString(16).padStart(2, "0")).join("");
let csrf;
async function request(path, method = "GET", body, headers = {}) {
    if (method !== "GET") {
        if (!csrf) {
            const session = await fetch("/api/session", {credentials: "same-origin"});
            if (!session.ok) throw Error("Sign in to Studio first");
            csrf = (await session.json()).csrf;
        }
        headers["x-csrf-token"] = csrf;
    }
    const response = await fetch(path, {method, body, headers, credentials: "same-origin"});
    if (!response.ok) throw Error(await response.text());
    return response;
}
function report(fn) {
    return async event => {
        event.preventDefault();
        try { await fn(); } catch (error) { show(error.message); }
    };
}
function display(job) {
    element("job").value = job.id;
    localStorage.setItem("studio-job-id", job.id);
    show(job);
    const list = element("outputs");
    list.replaceChildren();
    if (job.status !== "succeeded") return;
    for (const output of job.outputs) {
        const button = document.createElement("button");
        button.textContent = "Download " + output.name;
        button.onclick = report(async () => {
            const response = await request("/api/jobs/" + segment(job.id) + "/outputs/" + segment(output.name));
            const bytes = await response.arrayBuffer();
            if (bytes.byteLength !== output.length || await digest(bytes) !== output.digest ||
                response.headers.get("x-content-sha256") !== output.digest) throw Error("Output verification failed");
            const url = URL.createObjectURL(new Blob([bytes], {type: output.media_type}));
            const link = document.createElement("a");
            link.href = url;
            link.download = output.name;
            link.click();
            setTimeout(() => URL.revokeObjectURL(url), 1000);
        });
        list.append(button);
    }
}
element("key").value = crypto.randomUUID();
element("job").value = localStorage.getItem("studio-job-id") || "";
element("create").onsubmit = report(async () => {
    const file = element("file").files[0];
    if (!file) throw Error("Select an input file");
    const bytes = await file.arrayBuffer();
    const body = JSON.stringify({schema_version: 1, submission_key: element("key").value,
        model: element("model").value, operation: element("operation").value});
    const job = await (await request("/api/jobs", "POST", body, {"content-type": "application/json"})).json();
    element("job").value = job.id;
    localStorage.setItem("studio-job-id", job.id);
    await request("/api/jobs/" + segment(job.id) + "/inputs/" + segment(element("name").value),
        "PUT", bytes, {"content-type": element("media").value, "x-content-sha256": await digest(bytes)});
    display(await (await request("/api/jobs/" + segment(job.id) + "/submit", "POST")).json());
    element("key").value = crypto.randomUUID();
});
element("resume").onsubmit = report(async () => {
    display(await (await request("/api/jobs/" + segment(element("job").value))).json());
});
element("trace").onclick = report(async () => {
    show(await (await request("/api/jobs/" + segment(element("job").value) + "/trace")).json());
});
