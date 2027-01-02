// Get HTML elements
const htmlOutputElement = document.getElementById('messages');
const logOutputElement = document.getElementById('output');
const logMaxLines = 256;
let logLines = 0;
const htmlMaxMessages = 100; // Maximum number of messages to keep in HTML area
let htmlMessageCount = 0;

// Global variables
let currentStatus = 'Stopped';
let networkUrlDisplayed = false;
let serverStarted = false; // Flag to track if server has fully started
let updateInProgress = false; // True while an app update is downloading or staged for install

// The desktop app's own translations (app/translations/*.json), the ones
// main writes its messages with; the page's window.i18n only has the Web UI
// words. English fills a key the language lacks, as in main.
const desktopStrings = { current: {}, en: {} };

async function loadDesktopStrings(language) {
  if (!window.electronAPI || !window.electronAPI.getTranslations) return;
  try {
    desktopStrings.en = await window.electronAPI.getTranslations('en');
    desktopStrings.current = language && language !== 'en'
      ? await window.electronAPI.getTranslations(language)
      : desktopStrings.en;
  } catch (e) {
    console.warn('Could not load the desktop app translations:', e && e.message);
  }
}

// Returns null for a key with no translation, so the caller keeps its own text.
function desktopText(key, params = {}) {
  const find = (table) => key.split('.').reduce((v, k) => (v && typeof v === 'object' ? v[k] : undefined), table);
  let text = find(desktopStrings.current);
  if (typeof text !== 'string') text = find(desktopStrings.en);
  if (typeof text !== 'string') return null;
  Object.keys(params).forEach((name) => { text = text.split(`{{${name}}}`).join(params[name]); });
  return text;
}

// A line monadic.sh named (console.NAME): its translation with the values it
// carries (data-p-NAME), or the English it came with (data-i18n-en), after
// the icon it starts with. The values are put back as escaped text.
function escapeHTML(text) {
  return String(text).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;');
}

function retranslateConsoleLine(msg) {
  const values = {};
  msg.getAttributeNames().filter((name) => name.startsWith('data-p-')).forEach((name) => {
    values[name.slice(7)] = escapeHTML(msg.getAttribute(name));
  });
  const text = desktopText(msg.getAttribute('data-i18n-key'), values) ?? msg.getAttribute('data-i18n-en');
  if (text === null) return;
  const icon = msg.firstElementChild && msg.firstElementChild.tagName === 'I' ? `${msg.firstElementChild.outerHTML} ` : '';
  msg.innerHTML = icon + text;
}

// A status is kept in English in data-status, which the checks read; the
// label shows its translation (status.<lowercase, no spaces>).
function setStatusLabel(element, status) {
  element.dataset.status = status;
  element.textContent = desktopText(`status.${status.toLowerCase().replace(/\s+/g, '')}`) || status;
}

function relabelStatuses() {
  ['status', 'dockerStatus'].forEach((id) => {
    const element = document.getElementById(id);
    if (element && element.dataset.status) setStatusLabel(element, element.dataset.status);
  });
}

// Function to add copy functionality to code blocks
function addCopyToClipboardListener() {
  document.addEventListener('click', (event) => {
    // Check if the clicked element is a copy icon
    if (!event.target.classList.contains('fa-copy')) return;

    const codeElement = event.target.nextElementSibling;
    const text = codeElement.textContent;
    const icon = event.target;

    try {
      // Copy text to clipboard using document.execCommand
      const textarea = document.createElement('textarea');
      textarea.value = text;
      textarea.style.position = 'fixed';  // Fixed position to prevent scrolling on mobile
      textarea.style.opacity = 0;
      document.body.appendChild(textarea);
      textarea.select();
      
      const success = document.execCommand('copy');
      document.body.removeChild(textarea);
      
      if (!success) {
        throw new Error('execCommand copy failed');
      }
      
      // Show success indicator
      icon.classList.replace('fa-copy', 'fa-check');
      icon.style.color = '#DC4C64';
      setTimeout(() => {
        icon.classList.replace('fa-check', 'fa-copy');
        icon.style.color = '';
      }, 1000);
    } catch (err) {
      console.error("Failed to copy text: ", err);
      
      // Try fallback methods if execCommand fails
      try {
        if (window.electronAPI && typeof window.electronAPI.writeClipboard === 'function') {
          window.electronAPI.writeClipboard(text);
          
          // Show success indicator
          icon.classList.replace('fa-copy', 'fa-check');
          icon.style.color = '#DC4C64';
          setTimeout(() => {
            icon.classList.replace('fa-check', 'fa-copy');
            icon.style.color = '';
          }, 1000);
        } else if (navigator.clipboard && navigator.clipboard.writeText) {
          navigator.clipboard.writeText(text)
            .then(() => {
              // Show success indicator
              icon.classList.replace('fa-copy', 'fa-check');
              icon.style.color = '#DC4C64';
              setTimeout(() => {
                icon.classList.replace('fa-check', 'fa-copy');
                icon.style.color = '';
              }, 1000);
            })
            .catch(() => {
              // Show error indicator
              icon.classList.replace('fa-copy', 'fa-xmark');
              icon.style.color = '#DC4C64';
              setTimeout(() => {
                icon.classList.replace('fa-xmark', 'fa-copy');
                icon.style.color = '';
              }, 1000);
            });
        } else {
          throw new Error('No clipboard API available');
        }
      } catch (fallbackErr) {
        console.error("All clipboard methods failed: ", fallbackErr);
        
        // Show error indicator
        icon.classList.replace('fa-copy', 'fa-xmark');
        icon.style.color = '#DC4C64';
        setTimeout(() => {
          icon.classList.replace('fa-xmark', 'fa-copy');
          icon.style.color = '';
        }, 1000);
      }
    }
  });
}

// Add event listeners for command buttons
function addCommandListeners() {
  ['start', 'stop', 'restart', 'browser', 'sharedfolder', 'settings', 'exit'].forEach(id => {
    document.getElementById(id).addEventListener('click', () => {
      window.electronAPI.sendCommand(id);
    });
  });
}

// The container engine's name for the indicator, as the engine gives it
// (no name until it is known). Display only.
let engineName = null;

function drawEngineLabel(element) {
  element.textContent = '';
  const icon = document.createElement('i');
  icon.className = engineName === 'Docker' ? 'fa-brands fa-docker' : 'fa-solid fa-cubes';
  element.append(' ', icon, engineName ? ` ${engineName} ` : ' ');
}

// Function to update UI based on Docker status
function updateDockerStatusUI(isRunning) {
  const dockerStatusElement = document.getElementById('dockerStatus');
  const dockerLabelElement = document.getElementById('dockerLabel');

  if (dockerLabelElement) {
    dockerLabelElement.style.display = '';
    drawEngineLabel(dockerLabelElement);
  }
  
  if (dockerStatusElement) {
    dockerStatusElement.style.display = '';
    if (isRunning === 'not-installed') {
      setStatusLabel(dockerStatusElement, 'Not installed');
      dockerStatusElement.classList.remove('active');
      dockerStatusElement.classList.remove('blinking');
      dockerStatusElement.classList.add('inactive');
    } else if (isRunning) {
      setStatusLabel(dockerStatusElement, 'Running');
      dockerStatusElement.classList.remove('inactive');
      dockerStatusElement.classList.remove('blinking'); // Stop blinking when status is determined
      dockerStatusElement.classList.add('active');
    } else {
      setStatusLabel(dockerStatusElement, 'Stopped');
      dockerStatusElement.classList.remove('active');
      dockerStatusElement.classList.remove('blinking'); // Stop blinking when status is determined
      dockerStatusElement.classList.add('inactive');
    }
  }
}

// Function to update UI based on Monadic Chat status
function updateMonadicChatStatusUI(status) {
  const statusElement = document.getElementById('status');
  
  // Debug output to console to help diagnose status issues
  console.log(`Updating status UI: ${status}`);
  
  // (debug) originalStatus removed to avoid unused warnings
  
  
  // Special case: "Ready" shows Started only once the server is verified
  if (status === 'Ready') {
    if (serverStarted) {
      console.log("Server ready and serverStarted=true, showing Started");
      setStatusLabel(statusElement, "Started");
      statusElement.classList.remove('inactive');
      statusElement.classList.add('active');
      document.getElementById('browser').disabled = false;
    } else {
      console.log("Ready status but waiting for server verification, showing Finalizing");
      setStatusLabel(statusElement, "Finalizing");
      statusElement.classList.remove('active');
      statusElement.classList.add('inactive');
    }
  }
  
  // If status is changing to Stopped, reset the tracking flags
  if (status === 'Stopped') {
    networkUrlDisplayed = false;
    serverStarted = false;
  }
  
  // If status is changing to Starting, also reset the flags to ensure URL is shown
  if (status === 'Starting' || status === 'Restarting') {
    networkUrlDisplayed = false;
    serverStarted = false;
  }
  
  // Update current status globally so other functions can access it
  currentStatus = status;
  
  const buttons = {
    start: document.getElementById('start'),
    stop: document.getElementById('stop'),
    restart: document.getElementById('restart'),
    browser: document.getElementById('browser'),
    sharedfolder: document.getElementById('sharedfolder'),
    settings: document.getElementById('settings')
  };
  

  // Enable/disable buttons based on status
  if (status === 'Port in use'
    || status === 'Quitting'
    || status === 'Starting'
    || status === 'Restarting'
    || status === 'Stopping'
    || status === 'Building'
    || status === 'Uninstalling'
    || status === 'Importing' ||
    status === 'Exporting') {
    Object.values(buttons).forEach(button => button.disabled = true);
    statusElement.classList.remove('active');
    statusElement.classList.add('inactive');
    
    // Add blinking animation for Starting and Restarting
    if (status === 'Starting' || status === 'Restarting') {
      statusElement.classList.add('blinking');
    } else {
      statusElement.classList.remove('blinking');
    }
    
    buttons.sharedfolder.disabled = false;
    buttons.settings.disabled = false;
    setStatusLabel(statusElement, status);
  } else if (status === 'Running') {
    // For Running state, show "Starting" until server verification completes
    if (serverStarted) {
      // Only if serverStarted is true (should not happen normally with Running status)
      setStatusLabel(statusElement, "Started");
      statusElement.classList.remove('inactive');
      statusElement.classList.remove('blinking');
      statusElement.classList.add('active');
    } else {
      // Show "Starting" until server is verified
      setStatusLabel(statusElement, "Starting");
      statusElement.classList.remove('active');
      statusElement.classList.add('inactive');
      statusElement.classList.add('blinking'); // Keep blinking while starting
    }
    
    
    buttons.start.disabled = true;
    buttons.stop.disabled = false;
    buttons.restart.disabled = false;
    buttons.browser.disabled = false;
    buttons.sharedfolder.disabled = false;
    buttons.settings.disabled = false;
  } else if (status === 'Ready') {
    // Status already handled in the special case above
    // No additional processing needed here - avoid redundancy
    
    
    buttons.start.disabled = true;
    buttons.stop.disabled = false;
    buttons.restart.disabled = false;
    buttons.browser.disabled = false;
    buttons.sharedfolder.disabled = false;
    buttons.settings.disabled = false;
  } else if (status === 'Stopped') {
    setStatusLabel(statusElement, status);
    statusElement.classList.remove('active');
    statusElement.classList.remove('blinking');
    statusElement.classList.add('inactive');
    
    buttons.start.disabled = false;
    buttons.stop.disabled = true;
    buttons.restart.disabled = true;
    buttons.browser.disabled = true;
    buttons.sharedfolder.disabled = false;
    buttons.settings.disabled = false;
  } else {
    setStatusLabel(statusElement, status);
    statusElement.classList.remove('blinking');
    Object.values(buttons).forEach(button => button.disabled = true);
    buttons.sharedfolder.disabled = false;
    buttons.settings.disabled = false;
  }

  // While an app update is downloading or staged for install, keep Start and
  // Restart disabled so the user can't spin up the server underneath the
  // imminent relaunch.
  if (updateInProgress) {
    buttons.start.disabled = true;
    buttons.restart.disabled = true;
  }
}

// Track if we're in startup phase
let inStartupPhase = false;

// Function to write to the screen; `at` is when main sent it (a restore
// passes the time it was first shown).
function writeToScreen(text, at = Date.now()) {
  try {
    // Mark startup phase when we see the preparing message
    if (text.includes("Monadic Chat preparing")) {
      inStartupPhase = true;
      return; // Don't show the preparing message
    }
    
    // End startup phase when we see success
    if (text.includes("Connecting to server: success")) {
      inStartupPhase = false;
      return; // Don't show the success message
    }
    
    // Check the current interface language
    const interfaceLanguage = getCookie('interface-language') || 'en';
    
    // Don't show connection attempts during startup (English only)
    if (interfaceLanguage === 'en' && inStartupPhase && text.includes("Connecting to server: attempt")) {
      return;
    }
    
    // Don't show retry messages during startup (English only)
    if (interfaceLanguage === 'en' && inStartupPhase && text.includes("Retrying in")) {
      return;
    }
    
    // Don't show the emoji status messages
    if (text.includes("🚀 Starting Docker containers") || 
        text.includes("📦 Loading application modules") || 
        text.includes("⏳ Almost ready")) {
      return;
    }
    
    // Handle update check messages - replace the checking message
    // Check for update result messages by looking for specific icons instead of text
    const hasUpdateResult = text.includes('fa-circle-check') || // Success (latest version)
                           text.includes('fa-circle-exclamation') || // Warning (new version) or Error
                           text.includes('fa-circle-info'); // Info (failed to retrieve)
    
    if (hasUpdateResult) {
      // Find and remove the "Checking for updates..." message with spinner
      const paragraphs = htmlOutputElement.querySelectorAll('p');
      paragraphs.forEach(p => {
        if (p.querySelector('i.fa-sync.fa-spin')) {
          p.remove();
        }
      });
    }
    
    
  // Remove carriage return characters and trim
  text = text.replace(/\r\n|\r|\n/g, '\n').trim();

  // Removed plain-text fallback rendering to keep #messages strict.

    // Handle server start/stop events
    if (text === "[SERVER STOPPED]") {
      try { window.silentReconnectMode = true; } catch {}
      // Reset URL display flag on stop so restart shows it again
      networkUrlDisplayed = false;
      serverStarted = false;
      inStartupPhase = false;
      // Clear console output
      logOutputElement.textContent = '';
      logLines = 0;
      // Add stop message to messages area with timestamp
      const timestamp = new Date(at).toLocaleTimeString();
      const stopMessage = desktopText('messages.systemStopped', { time: timestamp }) || `System stopped at ${timestamp}`;
      // data-i18n-* lets a language change translate it again, like main's messages.
      htmlOutputElement.innerHTML += `<p class="msg-stopped" data-i18n-key="messages.systemStopped" data-i18n-params='${JSON.stringify({ time: timestamp })}'><i class="fa-solid fa-circle-stop"></i> ${stopMessage}</p>\n`;
      htmlMessageCount++;
      
      // Limit HTML messages to prevent memory issues
      if (htmlMessageCount > htmlMaxMessages) {
        const messages = htmlOutputElement.children;
        const messagesToRemove = htmlMessageCount - htmlMaxMessages;
        for (let j = 0; j < messagesToRemove && messages.length > 0; j++) {
          messages[0].remove();
        }
        htmlMessageCount = htmlMaxMessages;
      }
      
      htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
      // Don't display [SERVER STOPPED] in console output
      return;
    }
    if (text === "[SERVER STARTED]") {
      // Clear console output when server starts fresh
      logOutputElement.textContent = '';
      logLines = 0;
      // Don't add any message - just clear and return
      return;
    }
    

    // HTML tagged content - can appear on multiple lines
    if (text.includes("[HTML]:")) {
      // Check if [SERVER STARTED] is included in the HTML content
      let serverStartedFound = false;
      if (text.includes("[SERVER STARTED]")) {
        serverStartedFound = true;
        // Remove [SERVER STARTED] from the HTML text for processing
        text = text.replace(/\[SERVER STARTED\]/g, '').trim();
      }
      
      // Extract all HTML content by replacing the tag and preserving the rest
      // This regex handles both inline and multiline [HTML]: tags
      const parts = text.split(/\[HTML\]:\s*/g);
      
      // The first part (before any [HTML]: tag) goes to the log output if it exists
      if (parts[0].trim() !== '') {
        logOutputElement.textContent += parts[0].trim() + '\n';
        logLines += parts[0].split('\n').length;
        if (logLines > logMaxLines) {
          const lines = logOutputElement.textContent.split('\n');
          logOutputElement.textContent = lines.slice(-logMaxLines).join('\n');
          logLines = logMaxLines;
        }
        logOutputElement.scrollTop = logOutputElement.scrollHeight;
      }
      
      // All subsequent parts are HTML content (parts[1] and onwards)
      for (let i = 1; i < parts.length; i++) {
        if (parts[i].trim() !== '') {
          htmlOutputElement.innerHTML += parts[i].trim() + '\n';
          htmlMessageCount++;
          
          // Limit HTML messages to prevent memory issues
          if (htmlMessageCount > htmlMaxMessages) {
            const messages = htmlOutputElement.children;
            // Remove oldest messages, keeping the last htmlMaxMessages
            const messagesToRemove = htmlMessageCount - htmlMaxMessages;
            for (let j = 0; j < messagesToRemove && messages.length > 0; j++) {
              messages[0].remove();
            }
            htmlMessageCount = htmlMaxMessages;
          }
          
          htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
        }
      }
      
      // If [SERVER STARTED] was found, just clear the console
      if (serverStartedFound) {
        logOutputElement.textContent = '';
        logLines = 0;
      }
      
      return; // Don't process this as regular text
    } else if (text.includes("[ERROR]:")) {
      // Error content
      const message = text.replace("[ERROR]:", "").trim();
      htmlOutputElement.innerHTML += '<p><i class="fa-solid fa-circle-exclamation" style="color:#DC4C64;"></i> ' + message + '</p>\n';
      htmlMessageCount++;
      
      // Limit HTML messages to prevent memory issues
      if (htmlMessageCount > htmlMaxMessages) {
        const messages = htmlOutputElement.children;
        const messagesToRemove = htmlMessageCount - htmlMaxMessages;
        for (let j = 0; j < messagesToRemove && messages.length > 0; j++) {
          messages[0].remove();
        }
        htmlMessageCount = htmlMaxMessages;
      }
      
      htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
      return; // Don't process this as regular text
    } else {
      // Regular output to the console log area
      logOutputElement.textContent += text + '\n';
      logLines++;
      if (logLines > logMaxLines) {
        const lines = logOutputElement.textContent.split('\n');
        logOutputElement.textContent = lines.slice(-logMaxLines).join('\n');
        logLines = logMaxLines;
      }
      logOutputElement.scrollTop = logOutputElement.scrollHeight;
    }
  } catch (error) {
    console.error('Error processing command output:', error);
    // Notify user if an error occurs with more specific message
    const errorMessage = error.message || 'Unknown error';
    htmlOutputElement.innerHTML += `<p><i class="fa-solid fa-circle-exclamation" style="color:#DC4C64;"></i> Error: ${errorMessage}</p>\n`;
    htmlMessageCount++;
    
    // Limit HTML messages to prevent memory issues
    if (htmlMessageCount > htmlMaxMessages) {
      const messages = htmlOutputElement.children;
      const messagesToRemove = htmlMessageCount - htmlMaxMessages;
      for (let j = 0; j < messagesToRemove && messages.length > 0; j++) {
        messages[0].remove();
      }
      htmlMessageCount = htmlMaxMessages;
    }
    
    htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
  }
}

// Image downloads: one line, updated in place until the download ends.
function showPullProgress(data) {
  if (!data || typeof data.text !== 'string') return;
  let line = document.getElementById('pull-progress-line');
  if (!line) {
    line = document.createElement('p');
    line.id = 'pull-progress-line';
    htmlOutputElement.appendChild(line);
    htmlMessageCount += 1;
  }
  line.textContent = data.text;
  if (data.done) line.removeAttribute('id');
  htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
}

function setEngineName(name) {
  // The characters main.js keeps in an engine or context name.
  if (typeof name !== 'string' || !/^[\w .,:()/@+-]{1,128}$/.test(name)) return;
  engineName = name;
  const label = document.getElementById('dockerLabel');
  if (label) drawEngineLabel(label);
}

// Disable Start/Restart while an app update download/staging is in flight,
// and restore the normal controls if the user defers ("Later").
function applyUpdateBusy(busy) {
  updateInProgress = !!busy;
  // Re-apply the current status so the guard takes effect immediately.
  updateMonadicChatStatusUI(currentStatus);
  // Keep the inline "Download & Install" button in sync: disabled while a
  // download is in flight, re-enabled if it errors (busy=false) so the user
  // can retry.
  if (window.MonadicUpdateUI && typeof window.MonadicUpdateUI.setUpdateButtonsBusy === 'function') {
    window.MonadicUpdateUI.setUpdateButtonsBusy(htmlOutputElement, !!busy);
  }
}

// Handle controls update from main process
function applyControls(data) {
  const { status, disableControls } = data;
  if (disableControls) {
    // Disable all controls during operations
    const buttons = {
      start: document.getElementById('start'),
      stop: document.getElementById('stop'),
      restart: document.getElementById('restart'),
      browser: document.getElementById('browser')
    };
    Object.values(buttons).forEach(button => button.disabled = true);
  } else {
    // Update controls based on status
    updateMonadicChatStatusUI(status);
  }
}

// A click on the server's address copies it. Listened for on the area, and
// the address kept in the markup: a message added meanwhile makes the area's
// elements anew.
htmlOutputElement.addEventListener('click', (event) => {
  const shown = event.target.closest('.network-url');
  if (!shown) return;
  navigator.clipboard.writeText(shown.dataset.address).then(() => {
    shown.textContent = `✓ ${desktopText('messages.addressCopied') || 'Copied'}`;
    setTimeout(() => {
      htmlOutputElement.querySelectorAll('.network-url').forEach((el) => { el.textContent = el.dataset.address; });
    }, 1000);
  }).catch((e) => console.warn('Could not copy the address:', e && e.message));
});

// Show the server's address once per start
function showNetworkUrl(data) {
  if (!networkUrlDisplayed && data && data.localIP) {
    // Don't hide startup animation here - let it complete naturally

    const networkUrl = `http://${data.localIP}:4567`;
    const availableAt = desktopText('messages.systemAvailableAt') || 'System available at';
    const urlMessage = `<p><i class="fa-solid fa-laptop" style="color:#66ccff;"></i> <span data-i18n-key="messages.systemAvailableAt">${availableAt}</span>: <span class="network-url" data-address="${networkUrl}" style="cursor:pointer; text-decoration:underline; color:#66ccff;">${networkUrl}</span></p>`;

    // Write directly to HTML output instead of going through writeToScreen
    htmlOutputElement.innerHTML += urlMessage + '\n';
    htmlMessageCount++;

    // Limit HTML messages to prevent memory issues
    if (htmlMessageCount > htmlMaxMessages) {
      const messages = htmlOutputElement.children;
      const messagesToRemove = htmlMessageCount - htmlMaxMessages;
      for (let j = 0; j < messagesToRemove && messages.length > 0; j++) {
        messages[0].remove();
      }
      htmlMessageCount = htmlMaxMessages;
    }

    htmlOutputElement.scrollTop = htmlOutputElement.scrollHeight;
    networkUrlDisplayed = true;

    // Mark server as fully started when network URL is displayed
    serverStarted = true;

    // Update status indicator if status is Ready or Finalizing
    const statusElement = document.getElementById('status');
    if (statusElement && (statusElement.dataset.status === "Finalizing" || currentStatus === 'Ready' || statusElement.dataset.status === "Starting" || statusElement.dataset.status === "Started")) {
      console.log("Network URL displayed - updating status to Started");
      setStatusLabel(statusElement, "Started");
      statusElement.classList.remove('inactive');
      statusElement.classList.remove('blinking'); // Stop blinking when started
      statusElement.classList.add('active');
    }
  }
}

// Auto-update download progress: update a SINGLE in-place line + bar (see
// app/update-ui.js) instead of appending one line per milestone.
function showDownloadProgress(progress) {
  if (window.MonadicUpdateUI) window.MonadicUpdateUI.renderDownloadProgress(htmlOutputElement, progress);
}

// Clear both message areas
function clearMessages() {
  htmlOutputElement.innerHTML = '';
  logOutputElement.textContent = '';
  logLines = 0;
  htmlMessageCount = 0;
}

function resetDisplay(lastUpdateResult) {
  clearMessages();

  // Reset flags
  networkUrlDisplayed = false;
  serverStarted = false;
  inStartupPhase = false;

  // Show the initial message.
  const pressStart = desktopText('messages.pressStartButton')
    || 'Press <b>start</b> button to initialize the server.';
  const initialMessage = `
      <p><b>Monadic Chat</b></p>
      <p>${pressStart}</p>
      <hr />`;

  htmlOutputElement.innerHTML = initialMessage;
  htmlMessageCount = 3; // Count initial messages (title, start instruction, hr)

  // Show the last update check result if available
  if (lastUpdateResult) {
    // Remove [HTML]: prefix if present
    let updateMessage = lastUpdateResult;
    if (updateMessage.startsWith('[HTML]: ')) {
      updateMessage = updateMessage.substring(8);
    }
    htmlOutputElement.innerHTML += updateMessage;
    htmlMessageCount++; // Count the update message
  }
}

// The messages main keeps for the console, by channel: a restore replays
// them through the same functions the live ones use.
const consoleMessageHandlers = {
  'command-output': (args, at) => writeToScreen(args[0], at),
  'display-network-url': (args) => showNetworkUrl(args[0]),
  'pull-progress': (args) => showPullProgress(args[0]),
  'update-download-progress': (args) => showDownloadProgress(args[0]),
  'reset-display-to-initial': (args) => resetDisplay(args[0])
};

// Show what main has kept: the recent messages in order, then its current
// state (version, engine, statuses and which buttons work).
function restoreConsole(snapshot) {
  if (!snapshot) return;
  const entries = Array.isArray(snapshot.entries) ? snapshot.entries : [];
  const state = snapshot.state || {};
  clearMessages();
  networkUrlDisplayed = false;
  serverStarted = false;
  inStartupPhase = false;
  entries.forEach((entry) => {
    const handler = entry && consoleMessageHandlers[entry.channel];
    if (handler) handler(entry.args || [], entry.at);
  });

  if (typeof state.version === 'string') document.getElementById('version').textContent = state.version;
  if (state.engineName !== undefined) setEngineName(state.engineName);
  if (state.dockerStatus !== undefined) updateDockerStatusUI(state.dockerStatus);
  // Whether the address was shown for the server now running, even if that
  // line has left the kept messages.
  serverStarted = !!state.serverStarted;
  networkUrlDisplayed = networkUrlDisplayed || serverStarted;
  if (typeof state.status === 'string') currentStatus = state.status;
  // Applies the status with the update guard.
  applyUpdateBusy(state.updateBusy);
  if (state.controls && state.controls.disableControls) applyControls(state.controls);
}

// Initialize event listeners when DOM is loaded
document.addEventListener('DOMContentLoaded', () => {
  addCopyToClipboardListener();
  addCommandListeners();

  const dockerStatusElement = document.getElementById('dockerStatus');
  dockerStatusElement.classList.add('inactive');
  dockerStatusElement.classList.add('blinking'); // Add blinking for initial checking
  setStatusLabel(dockerStatusElement, 'Checking');
  
  // Update version
  window.electronAPI.onUpdateVersion((_event, ver) => {
    const versionElement = document.getElementById('version');
    versionElement.textContent = ver;
  });
  
  // Note: Update messages are now sent via 'command-output' and displayed in the main message area

  // Update docker status
  window.electronAPI.onUpdateDockerStatusIndicator((_event, isRunning) => {
    updateDockerStatusUI(isRunning); 
  });
  if (window.electronAPI.onPullProgress) {
    window.electronAPI.onPullProgress((_event, data) => showPullProgress(data));
  }
  if (window.electronAPI.onEngineName) {
    window.electronAPI.onEngineName((_event, name) => setEngineName(name));
  }

  // Update Monadic Chat status 
  // The checks need the English status; the label is translated here.
  window.electronAPI.onUpdateStatusIndicator((_event, status) => {
    updateMonadicChatStatusUI(status);
  });

  window.electronAPI.onUpdateBusy((_event, busy) => applyUpdateBusy(busy));

  // Handle controls update from main process
  window.electronAPI.onUpdateControls((_event, data) => applyControls(data));

  // Enable browser button when server is ready
  window.electronAPI.onServerReady(() => {
    document.getElementById('browser').disabled = false;
  });
  
  // Listen for network URL display command
  window.electronAPI.onDisplayNetworkUrl((_event, data) => showNetworkUrl(data));

  window.electronAPI.onDisableUI(() => {
    const buttons = {
      start: document.getElementById('start'),
      stop: document.getElementById('stop'),
      restart: document.getElementById('restart'),
    };
    Object.values(buttons).forEach(button => button.disabled = true);
  });

  // Handle command output
  window.electronAPI.onCommandOutput((_event, output) => {
    writeToScreen(output);
  });

  if (window.electronAPI.onUpdateDownloadProgress) {
    window.electronAPI.onUpdateDownloadProgress((_event, progress) => showDownloadProgress(progress));
  }
  // Wire the "Download & Install" button embedded in the update-available
  // message to the existing check-for-updates flow.
  if (window.MonadicUpdateUI) {
    window.MonadicUpdateUI.attachUpdateButtonHandler(htmlOutputElement, window.electronAPI);
  }

  // Handle clear messages command
  window.electronAPI.onClearMessages(() => clearMessages());

  // Handle reset display command
  window.electronAPI.onResetDisplay((_event, lastUpdateResult) => resetDisplay(lastUpdateResult));

  // On each load main sends what the console has shown so far and its state.
  if (window.electronAPI.onConsoleRestore) {
    window.electronAPI.onConsoleRestore((_event, snapshot) => restoreConsole(snapshot));
  }

  // Initialize Web UI translations if available
  if (window.webUIi18n) {
    // Try to get saved language from cookie first
    const cookieMatch = document.cookie.match(/ui-language=([^;]+)/);
    if (cookieMatch && cookieMatch[1]) {
      console.log('[MainScreen] Setting language from cookie:', cookieMatch[1]);
      window.webUIi18n.setLanguage(cookieMatch[1]);
    } else {
      // Set default language to English
      console.log('[MainScreen] No cookie found, setting default language to English');
      window.webUIi18n.setLanguage('en');
    }
  }
  
  // main sends the language once the page has loaded; until then use the
  // saved one, or English.
  const savedLanguage = (document.cookie.match(/ui-language=([^;]+)/) || [])[1] || 'en';
  loadDesktopStrings(savedLanguage).then(relabelStatuses);

  // Listen for UI language changes
  window.electronAPI.onUILanguageChanged(async (_event, data) => {
    if (data.language) {
      await loadDesktopStrings(data.language);
      relabelStatuses();

      // Save to cookie for persistence
      document.cookie = `ui-language=${data.language}; path=/; max-age=31536000`;
      
      // Update i18n instance
      if (window.i18n) {
        window.i18n.setLanguage(data.language);
      }
      
      // Update Web UI language if available
      if (window.webUIi18n) {
        window.webUIi18n.setLanguage(data.language);
      }
      
      // Re-translate all messages in #messages
      const htmlOutput = document.getElementById('messages');
      if (htmlOutput) {
        // Find all translatable messages
        const translatableMessages = htmlOutput.querySelectorAll('[data-i18n-key]');
        translatableMessages.forEach(msg => {
          const key = msg.getAttribute('data-i18n-key');
          if (key.startsWith('console.')) {
            retranslateConsoleLine(msg);
            return;
          }
          const _type = msg.getAttribute('data-i18n-type');
          const paramsStr = msg.getAttribute('data-i18n-params');
          let params = {};
          try {
            params = JSON.parse(paramsStr || '{}');
          } catch {
            // Ignore parse errors
          }

          // main wrote these with the desktop app's translations
          const translatedText = desktopText(key, params);
          if (translatedText !== null) {

            // Preserve nested interactive children that carry their own
            // data-i18n-key (e.g. the inline "Download & Install" button in
            // the update-available message) — rebuilding innerHTML from the
            // translated text alone would wipe them. The same forEach visits
            // those children later and re-translates their own labels.
            const preserved = Array.from(msg.children).filter(function (c) {
              return c.nodeType === 1 && c.hasAttribute('data-i18n-key');
            });

            // Find the icon if exists
            const icon = msg.querySelector('i.fa-solid');
            if (icon) {
              // Update text while preserving icon
              const iconHTML = icon.outerHTML;
              msg.innerHTML = iconHTML + ' ' + translatedText;
            } else {
              msg.textContent = translatedText;
            }

            preserved.forEach(function (el) { msg.appendChild(el); });
          }
        });
      }
    }
  });

});


// Adjust the heights on window resize
window.addEventListener('resize', function() {
  const currentRatio = document.getElementById('messages').offsetHeight / (document.getElementById('messages').offsetHeight + document.getElementById('output').offsetHeight);
  setInitialHeights(currentRatio);
});

// Function to set initial heights based on a ratio
function setInitialHeights(ratio) {
  const wrapperHeight = document.querySelector('.message-wrapper').clientHeight - divider.offsetHeight;
  const messagesHeight = wrapperHeight * ratio;
  const outputHeight = wrapperHeight - messagesHeight;
  document.getElementById('messages').style.height = `${messagesHeight}px`;
  output.style.height = `${outputHeight}px`;
}

// Set the initial ratio
setInitialHeights(0.75); // Adjust this value to your preferred starting ratio

// Add the draggable functionality
divider.addEventListener('mousedown', function(e) {
  isDragging = true;
  e.preventDefault(); // Prevent text selection during drag
});

document.addEventListener('mousemove', function(e) {
  if (!isDragging) return;
  const totalHeight = messageWrapper.clientHeight - divider.offsetHeight;
  const messagesHeight = e.clientY - messageWrapper.offsetTop - divider.offsetHeight / 2;
  const outputHeight = totalHeight - messagesHeight;
  messages.style.height = `${messagesHeight}px`;
  output.style.height = `${outputHeight}px`;
});

document.addEventListener('mouseup', function(_e) {
  isDragging = false;
});
