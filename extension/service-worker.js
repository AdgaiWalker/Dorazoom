/**
 * DoraZoom — Visual AI Inspector (Manifest V3 Service Worker)
 * Ephemeral, stateless, pure async/await.
 */

const SHARE_API_ENDPOINT = 'https://s.dorazoom.goodloop.si/api/shares';
const MCP_HANDOFF_ENDPOINT = 'http://127.0.0.1:47831/handoff';
const MCP_HANDOFF_TIMEOUT_MS = 150;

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

  if (message.type === 'DORAZOOM_UPLOAD_SHARE') {
    (async () => {
      try {
        const resp = await fetch(SHARE_API_ENDPOINT, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json',
            'X-DoraZoom-Source': 'extension',
            'X-DoraZoom-Lang': typeof message.lang === 'string' ? message.lang : 'en'
          },
          body: JSON.stringify({
            imageBase64: message.imageBase64,
            mimeType: 'image/png',
            title: typeof message.title === 'string' ? message.title.slice(0, 140) : '',
            lang: typeof message.lang === 'string' ? message.lang : 'en'
          })
        });
        const data = await resp.json().catch(() => null);
        if (!resp.ok || !data || !data.ok || typeof data.url !== 'string') {
          sendResponse({
            ok: false,
            error: (data && data.error) || `HTTP ${resp.status}`
          });
          return;
        }
        sendResponse({
          ok: true,
          id: data.id,
          url: data.url,
          imageUrl: data.imageUrl,
          expiresAt: data.expiresAt
        });
      } catch (err) {
        sendResponse({
          ok: false,
          error: err instanceof Error ? err.message : String(err)
        });
      }
    })();
    return true;
  }

  if (message.type === 'DORAZOOM_MCP_HANDOFF') {
    (async () => {
      const controller = new AbortController();
      const timer = setTimeout(() => controller.abort(), MCP_HANDOFF_TIMEOUT_MS);
      try {
        const resp = await fetch(MCP_HANDOFF_ENDPOINT, {
          method: 'POST',
          headers: {
            'Content-Type': 'application/json'
          },
          body: JSON.stringify(message.payload || {}),
          signal: controller.signal
        });
        sendResponse({ ok: resp.ok });
      } catch {
        // Silent no-op when dorazoom-mcp is not running locally.
        sendResponse({ ok: false, skipped: true });
      } finally {
        clearTimeout(timer);
      }
    })();
    return true;
  }

  return false;
});
