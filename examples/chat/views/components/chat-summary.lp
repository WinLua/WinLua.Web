<?lua local function body() ?>
<p><span data-chat-count><?= #chats ?></span> saved conversations</p>
<?lua end ?>
<?lua local function heading() ?>Workspace summary<?lua end ?>
<?lua include("components/panel.lp", {slots = {heading = heading, body = body}}) ?>
