<!doctype html>
<?lua if sidebar then ?><html lang="en" hx-history="false"><?lua else ?><html lang="en"><?lua end ?>
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>WinLua Studio · Chat</title>
<link rel="stylesheet" href="/chat.css">
<?lua if sidebar == "htmx" then ?>
<script src="/vendor/htmx-2.0.11/htmx.min.js" defer></script>
<?lua end ?>
<script src="/chat.js" defer></script>
</head>
<body>
<svg class="symbols" xmlns="http://www.w3.org/2000/svg" aria-hidden="true">
<defs>
  <linearGradient id="orb" x1="0" y1="0" x2="0.8" y2="1">
    <stop stop-color="#a6e7ff"/><stop offset=".4" stop-color="#9c9bff"/><stop offset=".85" stop-color="#7861e4"/><stop offset="1" stop-color="#5448ba"/>
  </linearGradient>
  <linearGradient id="rim"><stop stop-color="#a59bfe"/><stop offset="1" stop-color="#89d5ff"/></linearGradient>
  <symbol id="mark" viewBox="0 0 40 40">
    <path d="M31 24A14 14 0 0 1 16 5a15.7 15.7 0 1 0 18 19Z" fill="url(#orb)"/>
    <circle cx="26" cy="12" r="6" fill="currentColor"/>
    <circle cx="36" cy="4" r="2.6" fill="currentColor"/>
  </symbol>
  <symbol id="star" viewBox="0 0 20 20"><path d="M10 0Q11 9 20 10Q11 11 10 20Q9 11 0 10Q9 9 10 0" fill="currentColor"/></symbol>
  <symbol id="orbit" viewBox="0 0 300 136">
    <g fill="none" stroke="currentColor" stroke-width=".85">
      <ellipse cx="150" cy="71" rx="108" ry="26" transform="rotate(-17 150 71)" opacity=".48"/>
      <ellipse cx="150" cy="71" rx="129" ry="36" transform="rotate(-17 150 71)" opacity=".19"/>
    </g>
    <circle cx="150" cy="69" r="46" fill="url(#orb)"/>
    <path d="M131 27a46 46 0 0 0 55 70c-18 11-42 9-56-6-17-18-17-45 1-64" fill="#5444cc" opacity=".38"/>
    <path d="M118 79q36-31 76-23M121 86q41-30 74-23M128 92q28-20 65-23M137 98q20-14 54-21M149 102q18-10 39-15" stroke="#dee3ff" opacity=".3" stroke-width="1.2" fill="none"/>
    <path d="M47 102C58 136 251 76 253 40" stroke="url(#rim)" stroke-width="3.2" fill="none" stroke-linecap="round"/>
    <circle cx="196" cy="22" r="8.5" fill="url(#orb)"/>
    <circle cx="75" cy="109" r="4" fill="currentColor"/>
    <use href="#star" x="66" y="33" width="17" height="17"/>
    <use href="#star" x="222" y="86" width="13" height="13"/>
    <use href="#star" x="97" y="17" width="8" height="8"/>
    <g fill="currentColor" opacity=".65"><circle cx="64" cy="67" r="2"/><circle cx="32" cy="59" r="1.5"/><circle cx="212" cy="105" r="1.8"/><circle cx="272" cy="70" r="1.5"/><circle cx="243" cy="22" r="1.8"/></g>
  </symbol>
  <symbol id="plus" viewBox="0 0 24 24"><path d="M12 5v14M5 12h14"/></symbol>
  <symbol id="bubble" viewBox="0 0 24 24"><path d="M8 19 4 21l1-5A9 9 0 1 1 8 19Z"/></symbol>
  <symbol id="trash" viewBox="0 0 24 24"><path d="M4 7h16M9 7V4h6v3M7 7l1 13h8l1-13M10 10v7m4-7v7"/></symbol>
  <symbol id="sun" viewBox="0 0 24 24"><circle cx="12" cy="12" r="4"/><path d="M12 2v2m0 16v2M2 12h2m16 0h2M5 5l1.5 1.5M17.5 17.5 19 19M5 19l1.5-1.5m11-11L19 5"/></symbol>
  <symbol id="moon" viewBox="0 0 24 24"><path d="M21 13A9 9 0 0 1 11 3a9 9 0 1 0 10 10Z"/></symbol>
  <symbol id="screen" viewBox="0 0 24 24"><rect x="3" y="4" width="18" height="13" rx="2"/><path d="M12 17v3m-4 0h8"/></symbol>
  <symbol id="arrow" viewBox="0 0 24 24"><path d="M5 12h14m-6-6 6 6-6 6"/></symbol>
  <symbol id="bars" viewBox="0 0 24 24"><path d="M3 6h18M3 12h14M3 18h18"/></symbol>
  <symbol id="logout-mark" viewBox="0 0 24 24"><path d="M10 4H4v16h6M9 12h12m-5-5 5 5-5 5"/></symbol>
  <symbol id="code" viewBox="0 0 24 24"><path d="m7 7-5 5 5 5m10-10 5 5-5 5M14 4l-4 16"/></symbol>
  <symbol id="pen" viewBox="0 0 24 24"><path d="m4 16 12-12q2-2 4 0t0 4L8 20l-5 1 1-5ZM14 6l4 4"/></symbol>
  <symbol id="idea" viewBox="0 0 24 24"><path d="M9 17C9 14 5 14 5 9a7 7 0 0 1 14 0c0 5-4 5-4 8ZM10 21h4"/></symbol>
  <symbol id="lock" viewBox="0 0 24 24"><rect x="5" y="10" width="14" height="11" rx="2"/><path d="M8 10V7a4 4 0 1 1 8 0v3m-4 5v2"/></symbol>
</defs>
</svg>
<div class="themes" role="group" aria-label="Appearance">
  <button data-theme-choice="light" aria-label="Light mode" title="Light"><svg class="icon"><use href="#sun"/></svg></button>
  <button data-theme-choice="system" aria-label="Use system theme" title="System"><svg class="icon"><use href="#screen"/></svg></button>
  <button data-theme-choice="dark" aria-label="Dark mode" title="Dark"><svg class="icon"><use href="#moon"/></svg></button>
</div>
<section id="login-screen" class="login-screen">
  <div class="login-card">
    <div class="brand"><svg class="brand-mark"><use href="#mark"/></svg>WinLua <span>Studio</span></div>
    <svg class="orbit" aria-hidden="true"><use href="#orbit"/></svg>
    <h1>Welcome back</h1>
    <p>Sign in to your private workspace.</p>
    <form id="login-form" method="post" action="/api/login">
      <label for="username">Username</label><input id="username" name="username" autocomplete="username" required>
      <label for="password">Password</label><input id="password" name="password" type="password" autocomplete="current-password" required>
      <button class="primary" type="submit">Sign in <svg class="icon"><use href="#arrow"/></svg></button>
    </form>
    <p id="login-error" class="error" role="alert"></p>
  </div>
</section>
<?lua if sidebar then ?><span id="sidebar-mode" hidden><?= sidebar ?></span><?lua end ?>
<?lua if sidebar then ?><span id="sidebar-session" hidden><?= session_key ?></span><?lua end ?>
<div id="workspace" class="workspace" hidden>
  <button id="scrim" aria-label="Close conversations" hidden></button>
  <aside class="sidebar" id="sidebar" aria-label="Conversation navigation">
    <div class="brand"><svg class="brand-mark"><use href="#mark"/></svg>WinLua <span>Studio</span></div>
    <button id="new-chat" class="primary"><svg class="icon"><use href="#plus"/></svg>New chat</button>
    <?lua if sidebar then ?>
      <?lua local function heading() ?>Recent chats<?lua end ?>
      <?lua local function body() ?>
        <nav id="chat-list" aria-label="Saved conversations">
          <?lua include("components/chat-list.lp", {chats = chats}) ?>
        </nav>
      <?lua end ?>
      <?lua include("components/panel.lp", {slots = {heading = heading, body = body}}) ?>
    <?lua else ?>
      <div class="side-heading">Recent chats</div>
      <nav id="chat-list" aria-label="Saved conversations"></nav>
    <?lua end ?>
    <?lua if trial_enabled and not sidebar then ?>
      <div id="trial-links" hidden><a href="/ui/studio?sidebar=fetch">Try HTML sidebar</a> · <a href="/ui/studio?sidebar=htmx">Try HTMX sidebar</a></div>
    <?lua end ?>
    <?lua if sidebar then include("components/chat-summary.lp", {chats = chats}) end ?>
    <div class="account">
      <div class="avatar" id="avatar" aria-hidden="true"></div>
      <div class="account-name"><strong id="account-name"></strong><small>Local account</small></div>
      <button id="logout" class="quiet" title="Sign out" aria-label="Sign out"><svg class="icon"><use href="#logout-mark"/></svg></button>
    </div>
  </aside>
  <main class="main">
    <header class="topbar">
      <button id="menu" class="quiet" aria-controls="sidebar" aria-expanded="false" aria-label="Show conversations"><svg class="icon"><use href="#bars"/></svg></button>
      <div class="model"><span class="dot"></span><strong id="mode">Torch-N</strong></div>
      <div id="studio-actions" hidden>
        <label id="model-picker">Model <select id="chat-model" aria-label="Conversation model"></select></label>
        <a id="studio-jobs" href="/studio/jobs">Jobs</a>
      </div>
      <h1 id="chat-title">New chat</h1>
      <button id="delete-chat" class="quiet delete" hidden title="Delete chat" aria-label="Delete chat"><svg class="icon"><use href="#trash"/></svg></button>
    </header>
    <div id="notice" class="notice" role="status" aria-live="polite"></div>
    <section id="transcript" class="transcript" aria-label="Conversation" tabindex="0">
      <div id="empty" class="empty">
        <svg class="orbit" aria-hidden="true"><use href="#orbit"/></svg>
        <h2>What’s on your mind?</h2>
        <p>Start a conversation or try a prompt below.</p>
        <div class="starters">
          <button class="starter" data-prompt="Explain Lua coroutines with a short example."><svg class="icon"><use href="#code"/></svg><strong>Explore code</strong><span>Explain Lua coroutines</span></button>
          <button class="starter" data-prompt="Help me draft a short update about my project."><svg class="icon"><use href="#pen"/></svg><strong>Write a draft</strong><span>Share a project update</span></button>
          <button class="starter" data-prompt="Suggest three useful apps that could run completely offline."><svg class="icon"><use href="#idea"/></svg><strong>Brainstorm</strong><span>Imagine an offline app</span></button>
        </div>
      </div>
      <div id="messages" class="messages"></div>
    </section>
    <div class="composer-wrap">
      <form id="compose" class="composer">
        <label class="sr-only" for="message">Message</label>
        <textarea id="message" rows="2" placeholder="Type a message…" required></textarea>
        <div class="compose-actions"><span id="byte-count">0 / 768 bytes</span>
          <span class="shortcut">Shift + Enter for a new line</span>
          <button id="stop" type="button" class="quiet" hidden>Stop</button>
          <button id="send" class="primary" type="submit" title="Send message" aria-label="Send message"><svg class="icon"><use href="#arrow"/></svg></button>
        </div>
      </form>
      <p class="footnote"><svg class="icon"><use href="#lock"/></svg> Conversations stay on this server</p>
    </div>
  </main>
</div>
</body>
</html>
