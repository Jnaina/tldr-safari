// TLDR background: the toolbar button puts the reader scripts into the current tab; summarising requests from the
// page are passed to the app extension (Apple's on-device model), one piece per message.
const api = typeof browser !== 'undefined' ? browser : chrome;

api.action.onClicked.addListener(async (tab) => {
  try {
    await api.scripting.executeScript({ target: { tabId: tab.id }, files: ['extract.js', 'content.js'] });
  } catch (e) {
    console.error('TLDR: cannot run on this page', e);
  }
});

api.runtime.onMessage.addListener((msg, sender, sendResponse) => {
  if (!msg || !msg.tldr) return false;
  // Safari sends this to the containing app's extension handler; the application id is ignored there.
  api.runtime.sendNativeMessage('com.jnaina.tldr', msg.tldr)
    .then((r) => sendResponse(r || { error: 'No reply from TLDR.' }))
    .catch((e) => sendResponse({ error: 'TLDR could not reach its helper (' + (e && e.message ? e.message : e) + ').' }));
  return true;   // answer later
});
