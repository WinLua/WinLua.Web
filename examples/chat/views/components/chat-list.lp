<?lua if #chats == 0 then ?>
<p class="footnote">No saved conversations yet.</p>
<?lua else ?>
<?lua local function row(chat) ?>
<button data-chat-id="<?chat-id chat.id ?>"><svg class="icon" aria-hidden="true"><use href="#bubble"/></svg><span><?= chat.title ?></span></button>
<?lua end ?>
<?lua for _, chat in ipairs(chats) do row(chat) end ?>
<?lua end ?>
