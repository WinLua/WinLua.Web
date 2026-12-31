<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>WinLua Studio · Jobs</title>
<script src="/studio/jobs.js" defer></script>
</head>
<body>
<main>
<h1>Model jobs</h1>
<form id="create">
<p><label>Submission key <input id="key" required></label></p>
<p><label>Model <input id="model" required></label></p>
<p><label>Operation <input id="operation" value="predict" required></label></p>
<p><label>Input name <input id="name" value="input.json" required></label></p>
<p><label>Media type <select id="media">
<option value="application/json">JSON</option>
<option value="text/csv">CSV</option>
<option value="application/octet-stream">Binary</option>
</select></label></p>
<p><label>Input file <input id="file" type="file" required></label></p>
<button>Create, upload and submit</button>
</form>
<form id="resume">
<p><label>Job ID <input id="job" required></label> <button>Poll</button></p>
</form>
<pre id="status" aria-live="polite"></pre>
<div id="outputs"></div>
<button id="trace" type="button">Show prediction trace</button>
</main>
</body>
</html>
