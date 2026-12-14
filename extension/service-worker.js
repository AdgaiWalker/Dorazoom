/**
 * DoraZoom — Visual AI Inspector (Manifest V3 Service Worker)
 * Ephemeral, stateless, pure async/await.
 */

const RESTRICTED_PREFIXES = [
  'chrome://',
  'chrome-extension://',
  'edge://',
  'about:',
  'devtools://',
  'view-source:'
];

/**
 * Checks whether a tab URL is restricted from script injection.
 * Note: tab.url is populated on the activeTab during a direct user gesture.
 * @param {string | undefined} url
 * @returns {boolean}
 */
function isRestrictedUrl(url) {
  if (!url) return false;
  return (
    RESTRICTED_PREFIXES.some((prefix) => url.startsWith(prefix)) ||
    url.startsWith('https://chrome.google.com/webstore') ||
    url.startsWith('https://chromewebstore.google.com')
  );
}

/**
 * Injects or toggles the DoraZoom Visual AI Inspector overlay in the target tab.
 * @param {chrome.tabs.Tab} tab
 */
async function toggleInspectorInTab(tab) {
  if (!tab || typeof tab.id !== 'number') return;
  if (isRestrictedUrl(tab.url)) {
    try {
      await chrome.action.setBadgeText({ tabId: tab.id, text: '!' });
      await chrome.action.setBadgeBackgroundColor({ tabId: tab.id, color: '#EF4444' });
    } catch {
      // Ignore badge errors on closed/special tabs
    }
    return;
  }

  try {
    const response = await chrome.tabs.sendMessage(tab.id, {
      type: 'DORAZOOM_TOGGLE'
    });
    if (response && response.ok) {
      return;
    }
  } catch {
    // Content script not injected yet; inject below.
  }

  try {
    await chrome.scripting.insertCSS({
      target: { tabId: tab.id },
      files: ['content/overlay.css']
    });
    await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      files: ['content/overlay.js']
    });
  } catch (err) {
    console.error('[DoraZoom] Failed to inject overlay:', err);
  }
}

chrome.action.onClicked.addListener(async (tab) => {
  await toggleInspectorInTab(tab);
});

chrome.commands.onCommand.addListener(async (command) => {
  if (command !== 'toggle-inspector') return;
  try {
    const [tab] = await chrome.tabs.query({
      active: true,
      currentWindow: true
    });
    if (tab) {
      await toggleInspectorInTab(tab);
    }
  } catch (err) {
    console.error('[DoraZoom] Command toggle failed:', err);
  }
});

chrome.runtime.onMessage.addListener((message, sender, sendResponse) => {
  if (!message || typeof message.type !== 'string') {
    return false;
  }

  if (message.type === 'CAPTURE_VISIBLE_TAB') {
    (async () => {
      try {
        const windowId = sender?.tab?.windowId;
        const dataUrl = await chrome.tabs.captureVisibleTab(windowId, {
          format: 'png'
        });
        sendResponse({ ok: true, dataUrl });
      } catch (err) {
        sendResponse({
          ok: false,
          error: err instanceof Error ? err.message : String(err)
        });
      }
    })();
    return true;
  }

  if (message.type === 'DORAZOOM_SET_BADGE') {
    (async () => {
      try {
        const tabId = sender?.tab?.id;
        if (typeof tabId === 'number') {
          await chrome.action.setBadgeText({
            tabId,
            text: message.active ? 'ON' : ''
          });
          if (message.active) {
            await chrome.action.setBadgeBackgroundColor({
              tabId,
              color: '#FF4D4F'
            });
          }
        }
        sendResponse({ ok: true });
      } catch (err) {
        sendResponse({
          ok: false,
          error: err instanceof Error ? err.message : String(err)
        });
      }
    })();
    return true;
  }

  return false;
});
