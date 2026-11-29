// audio context
let audioCtx = null;
let playPromise = null;
let ttsAudio = null;

// Timer to close AudioContext after inactivity (for macOS audio compatibility)
let audioContextCloseTimer = null;
const AUDIO_CONTEXT_CLOSE_DELAY = 10000; // 10 seconds of inactivity

// Web Speech API voices storage
let webSpeechVoices = [];
let webSpeechInitialized = false;

// Schedule closing AudioContext after inactivity (for macOS audio compatibility)
function scheduleAudioContextClose() {
  const isMac = /Mac/.test(navigator.platform);
  if (!isMac) return; // Only needed for macOS

  // Clear any existing timer
  if (audioContextCloseTimer) {
    clearTimeout(audioContextCloseTimer);
  }

  // Schedule close after inactivity
  audioContextCloseTimer = setTimeout(() => {
    if (audioCtx && audioCtx.state !== 'closed') {
      audioCtx.close().catch(err => console.warn('Error closing AudioContext after inactivity:', err));
      audioCtx = null;
    }
    audioContextCloseTimer = null;
  }, AUDIO_CONTEXT_CLOSE_DELAY);
}

// Cancel scheduled AudioContext close (called when TTS starts)
function cancelAudioContextClose() {
  if (audioContextCloseTimer) {
    clearTimeout(audioContextCloseTimer);
    audioContextCloseTimer = null;
  }
}

// Create a lazy initializer for audioContext to prevent unnecessary contexts
function audioInit() {
  // Cancel any scheduled close since we're about to use audio
  cancelAudioContextClose();

  if (audioCtx === null || audioCtx.state === 'closed') {
    // Create a new AudioContext only when needed
    audioCtx = new AudioContext();

    // For macOS specifically, add an event listener to suspend context when window loses focus
    const isMac = /Mac/.test(navigator.platform);
    if (isMac) {
      window.addEventListener('blur', function() {
        if (audioCtx && audioCtx.state !== 'closed') {
          audioCtx.suspend().catch(err => console.warn('Error suspending AudioContext:', err));
        }
      }, { passive: true });
    }
  }

  if (audioCtx.state === 'suspended') {
    audioCtx.resume().catch(err => console.warn('Error resuming AudioContext:', err));
  }
}

// Helper function to determine voice provider and quality
function getVoiceProvider(voice) {
  const isMac = /Mac/.test(navigator.platform);
  
  // Check for Microsoft and Google first (explicit in name)
  if (voice.name.includes('Microsoft')) return 'Microsoft';
  if (voice.name.includes('Google')) return 'Google';
  
  // Check for Apple voices on Mac
  if (isMac && voice.localService && 
      !voice.name.includes('Google') && !voice.name.includes('Microsoft')) {
    return 'Apple';
  }
  
  // Check voiceURI for Apple pattern
  if (voice.voiceURI && voice.voiceURI.includes('com.apple.speech')) {
    return 'Apple';
  }
  
  return 'Unknown';
}

// Helper to determine if a voice is high quality
function isHighQualityVoice(voice) {
  // Apply the same logic as in filterHighQualityVoices
  // This ensures consistency between checking and filtering
  const testVoices = [voice];
  const result = filterHighQualityVoices(testVoices);
  return result.length > 0;
}

// Filter for high-quality voices
function filterHighQualityVoices(voices) {
  // Only exclude the most problematic voices (novelty/effects voices)
  const lowQualityAppleVoices = [
    'Bad News', 'Bahh', 'Bells', 'Boing', 'Bubbles', 
    'Cellos', 'Deranged', 'Good News', 'Hysterical', 'Pipe Organ', 
    'Trinoids', 'Whisper', 'Zarvox'
  ];

  // Core list of typical high-quality voices available on most Macs
  const knownGoodVoices = [
    // English
    'Samantha', 'Alex', 'Daniel', 'Fred', 'Karen', 'Moira', 'Tessa', 'Veena',
    // Japanese
    'Kyoko', 'Otoya', 'O-ren',
    // Other languages
    'Mei-Jia', 'Sin-ji', 'Ting-Ting', 'Yuna', 'Thomas', 'Amelie', 'Anna'
  ];
  
  // Apply more permissive filtering
  return voices.filter(voice => {
    const provider = getVoiceProvider(voice);
    const name = voice.name || '';
    
    // Always include Microsoft and Google voices
    if (provider === 'Microsoft' || provider === 'Google') {
      return true;
    }
    
    // For Apple voices, apply more permissive filtering
    if (provider === 'Apple') {
      // Exclude only the most problematic voices (novelty/effects voices)
      if (lowQualityAppleVoices.some(lowQuality => 
          name.toLowerCase().includes(lowQuality.toLowerCase()))) {
        return false;
      }
      
      // Include any voice with premium/neural indicators
      if (name.toLowerCase().includes('premium') || 
          name.toLowerCase().includes('neural') ||
          name.toLowerCase().includes('siri') ||
          (voice.voiceURI && (
            voice.voiceURI.toLowerCase().includes('premium') ||
            voice.voiceURI.toLowerCase().includes('enhanced')
          ))) {
        return true;
      }
      
      // Include known good voices list
      if (knownGoodVoices.some(goodVoice => 
          name.toLowerCase().includes(goodVoice.toLowerCase()))) {
        return true;
      }
      
      // Include any standard voice that isn't marked as excluded
      // and has a reasonable name length
      if (name.length >= 3 && !name.match(/^(com\.|sys\.|_)/i)) {
        return true;
      }
      
      // Fall through - include most voices by default 
      return true;
    }
    
    // Include most provider voices
    return true;
  });
}

// Initialize Web Speech API
function initWebSpeech() {
  // Check if Web Speech API is available
  if (typeof window.speechSynthesis === 'undefined') {
    console.warn('Web Speech API is not supported in this browser');
    return false;
  }

  // Initialize only once
  if (webSpeechInitialized) return true;
  
  // Get available voices
  webSpeechVoices = window.speechSynthesis.getVoices();
  
  // In some browsers, getVoices() returns an empty array on first call
  // A voiceschanged event is fired when voices are available
  if (webSpeechVoices.length === 0) {
    window.speechSynthesis.addEventListener('voiceschanged', function() {
      webSpeechVoices = window.speechSynthesis.getVoices();
      populateWebSpeechVoices();
    });
  } else {
    populateWebSpeechVoices();
  }
  
  webSpeechInitialized = true;
  return true;
}

// Function to reset all audio-related variables when switching TTS modes
function resetAudioVariables() {
  console.debug("Resetting audio variables for TTS mode switch");
  
  // Stop any ongoing Web Speech API
  if (typeof window.speechSynthesis !== 'undefined') {
    try {
      window.speechSynthesis.cancel();
    } catch (e) {
      console.warn('Error stopping speech synthesis:', e);
    }
  }
  
  // Stop and cleanup ttsAudio
  if (ttsAudio) {
    try {
      ttsAudio.pause();
      if (ttsAudio.srcObject) {
        ttsAudio.srcObject = null;
      }
      ttsAudio.src = "";
      ttsAudio.load();
      ttsAudio = null;
    } catch (e) {
      console.warn('Error cleaning up ttsAudio:', e);
    }
  }
  
  // Stop and cleanup window.audio
  if (window.audio) {
    try {
      window.audio.pause();
      if (window.audio.srcObject) {
        window.audio.srcObject = null;
      }
      window.audio.src = "";
      window.audio.load();
    } catch (e) {
      console.warn('Error cleaning up window.audio:', e);
    }
  }
  
  // Clear audio data queue
  if (typeof audioDataQueue !== 'undefined') {
    audioDataQueue = [];
  }
  
  // Clear SourceBuffer
  if (typeof sourceBuffer !== 'undefined' && sourceBuffer) {
    try {
      if (typeof processAudioDataQueue === 'function') {
        sourceBuffer.removeEventListener('updateend', processAudioDataQueue);
      }
      sourceBuffer = null;
    } catch (e) {
      console.warn('Error cleaning up sourceBuffer:', e);
    }
  }
  
  // Clear MediaSource
  if (typeof mediaSource !== 'undefined' && mediaSource) {
    try {
      if (mediaSource.readyState === 'open') {
        try {
          mediaSource.endOfStream();
        } catch (e) {
          console.warn('Error ending media source stream:', e);
        }
      }
      mediaSource = null;
    } catch (e) {
      console.warn('Error cleaning up mediaSource:', e);
    }
  }
  
  // For iOS-specific buffers
  if (typeof iosAudioBuffer !== 'undefined') {
    iosAudioBuffer = [];
  }
  if (typeof iosAudioQueue !== 'undefined') {
    iosAudioQueue = [];
  }
  if (typeof isIOSAudioPlaying !== 'undefined') {
    isIOSAudioPlaying = false;
  }
  if (typeof iosAudioElement !== 'undefined' && iosAudioElement) {
    try {
      iosAudioElement.pause();
      iosAudioElement.src = "";
      iosAudioElement.load();
      iosAudioElement = null;
    } catch (e) {
      console.warn('Error cleaning up iosAudioElement:', e);
    }
  }
  
  // Reset play promise
  playPromise = null;

  // For macOS: suspend immediately and schedule close after inactivity
  // This allows quick reuse while ensuring cleanup if not used again
  if (audioCtx && audioCtx.state !== 'closed') {
    audioCtx.suspend().catch(err => console.warn('Error suspending AudioContext:', err));
  }
  scheduleAudioContextClose();

  // Hide any spinners - respect Auto Speech mode
  if (typeof window.checkAndHideSpinner === 'function') {
    // Set both flags to true to ensure spinner hides (called on reset/stop/error)
    if (typeof window.setTtsPlaybackStarted === 'function') {
      window.setTtsPlaybackStarted(true);
    }
    window.checkAndHideSpinner();
  } else {
    const _spinnerEl = $id("monadic-spinner");
    $hide(_spinnerEl);
  }
}

// Populate the Web Speech voices in the dropdown
function populateWebSpeechVoices() {
  const webSpeechSelect = $id("webspeech-voice");
  if (!webSpeechSelect) return;

  webSpeechSelect.innerHTML = '';

  // Filter for high-quality voices
  const highQualityVoices = filterHighQualityVoices(webSpeechVoices);
  console.debug(`Found ${highQualityVoices.length} high-quality voices out of ${webSpeechVoices.length} total voices`);

  // Hide Web Speech option if no quality voices available
  const ttsProviderSelect = $id("tts-provider");
  const webspeechOption = ttsProviderSelect ? ttsProviderSelect.querySelector("option[value='webspeech']") : null;

  if (highQualityVoices.length === 0) {
    // Hide the webspeech option if no quality voices available
    $hide(webspeechOption);
    // If webspeech was selected, switch to a REAL enabled provider option.
    // (Setting a value with no matching <option> — the old "openai", which is
    // not one of the option values like "openai-audio" — leaves the select
    // with selectedIndex -1, i.e. blank/nothing selected.)
    if (ttsProviderSelect && ttsProviderSelect.value === "webspeech") {
      var firstEnabled = Array.from(ttsProviderSelect.options).find(function(o) {
        return !o.disabled && o.value !== "webspeech" && o.style.display !== "none";
      });
      if (firstEnabled) {
        ttsProviderSelect.value = firstEnabled.value;
        $dispatch(ttsProviderSelect, "change");
      }
    }
    return;
  } else {
    // Show the webspeech option if quality voices are available
    $show(webspeechOption);
  }

  // Group voices by language for better organization
  const voicesByLang = {};
  highQualityVoices.forEach(voice => {
    const lang = voice.lang || 'unknown';
    if (!voicesByLang[lang]) {
      voicesByLang[lang] = [];
    }
    voicesByLang[lang].push(voice);
  });

  // Sort languages alphabetically
  const sortedLangs = Object.keys(voicesByLang).sort();

  // Create language optgroups and add voices
  sortedLangs.forEach(lang => {
    // Create language group
    const languageGroup = document.createElement("optgroup");
    languageGroup.setAttribute("label", lang);

    // Sort voices by name within each language
    const sortedVoices = voicesByLang[lang].sort((a, b) => {
      return a.name.localeCompare(b.name);
    });

    // Add voices to this language group
    sortedVoices.forEach(voice => {
      // Get provider for display
      const provider = getVoiceProvider(voice);

      // Create a more informative label
      let qualityIndicator = "";

      // Add quality indicator if available
      if (voice.name.toLowerCase().includes('neural') ||
          voice.name.toLowerCase().includes('premium') ||
          (voice.voiceURI && (
            voice.voiceURI.includes('premium') ||
            voice.voiceURI.includes('enhanced')
          ))) {
        qualityIndicator = "★ ";  // Star for premium voices
      }

      const option = document.createElement("option");
      option.value = voice.name;
      option.textContent = `${qualityIndicator}${voice.name} [${provider}]`;
      option.setAttribute("data-provider", provider);
      option.setAttribute("data-lang", voice.lang);
      option.setAttribute("data-index", webSpeechVoices.indexOf(voice));
      option.setAttribute("title", `Voice: ${voice.name}\nProvider: ${provider}\nLanguage: ${voice.lang}`);

      // Mark default voice as selected or use saved voice
      if (window.savedWebspeechVoice && voice.name === window.savedWebspeechVoice) {
        option.selected = true;
      } else if (voice.default && !window.savedWebspeechVoice) {
        option.selected = true;
      }

      languageGroup.appendChild(option);
    });

    webSpeechSelect.appendChild(languageGroup);
  });

  // Try to select appropriate default voice if no default is set
  if (!webSpeechSelect.querySelector("option:checked")) {
    // Try to find a voice matching browser language
    const browserLang = navigator.language || 'en-US';
    let matchingOption = webSpeechSelect.querySelector(`option[data-lang^="${browserLang.split('-')[0]}"]`);

    // If no match, default to English if available
    if (!matchingOption) {
      matchingOption = webSpeechSelect.querySelector('option[data-lang^="en"]');
    }

    // Select the matching option
    if (matchingOption) {
      matchingOption.selected = true;
    }
  }

  // Add change event listener to save the selected voice in cookie
  webSpeechSelect.onchange = function() {
    const selectedVoice = this.value;
    if (selectedVoice && typeof setCookie === 'function') {
      setCookie('webspeech-voice', selectedVoice, 365); // Save for 1 year
      console.debug("Saved Web Speech voice to cookie:", selectedVoice);
    }
  };
}

// Speak text using Web Speech API
function speakWithWebSpeech(text, speed, callback) {
  // Check if Web Speech API is available
  if (typeof window.speechSynthesis === 'undefined') {
    console.error('Web Speech API is not supported in this browser');
    if (typeof callback === 'function') callback(false);
    // Hide spinner on error - respect Auto Speech mode
    if (typeof window.checkAndHideSpinner === 'function') {
      if (typeof window.setTextResponseCompleted === 'function') {
        window.setTextResponseCompleted(true);
      }
      if (typeof window.setTtsPlaybackStarted === 'function') {
        window.setTtsPlaybackStarted(true);
      }
      window.checkAndHideSpinner();
    } else {
      const _spinnerEl = $id("monadic-spinner");
    $hide(_spinnerEl);
    }
    return false;
  }
  
  // Get filtered high-quality voices
  const highQualityVoices = filterHighQualityVoices(webSpeechVoices);
  
  // If no high-quality voices available, fallback to cloud providers
  if (highQualityVoices.length === 0) {
    console.warn('No high-quality Web Speech voices available, falling back to cloud provider');
    const ttsProviderSelect = $id("tts-provider");
    if (ttsProviderSelect) {
      ttsProviderSelect.value = "openai";
      $dispatch(ttsProviderSelect, "change");
    }
    if (typeof callback === 'function') callback(false);
    // Hide spinner on error - respect Auto Speech mode
    if (typeof window.checkAndHideSpinner === 'function') {
      if (typeof window.setTextResponseCompleted === 'function') {
        window.setTextResponseCompleted(true);
      }
      if (typeof window.setTtsPlaybackStarted === 'function') {
        window.setTtsPlaybackStarted(true);
      }
      window.checkAndHideSpinner();
    } else {
      const _spinnerEl = $id("monadic-spinner");
      $hide(_spinnerEl);
    }
    return false;
  }

  // Cancel any previous speech
  window.speechSynthesis.cancel();

  // Create a new utterance
  const utterance = new SpeechSynthesisUtterance(text);

  // Set voice if selected
  const voiceSelect = $id("webspeech-voice");
  if (voiceSelect) {
    const voiceValue = voiceSelect.value;
    
    // Try to find the voice by name
    const selectedVoice = webSpeechVoices.find(v => v.name === voiceValue);
    
    if (selectedVoice) {
      utterance.voice = selectedVoice;
      
      // Log provider information for debugging
      const provider = getVoiceProvider(utterance.voice);
      console.debug(`Using ${provider} voice: ${utterance.voice.name}`);
    } else {
      // Fallback to index-based method (for backward compatibility)
      const voiceIndex = parseInt(voiceValue, 10);
      if (!isNaN(voiceIndex) && webSpeechVoices.length > voiceIndex) {
        utterance.voice = webSpeechVoices[voiceIndex];
        
        // Log provider information for debugging
        const provider = getVoiceProvider(utterance.voice);
        console.debug(`Using ${provider} voice by index: ${utterance.voice.name}`);
      }
    }
  }
  
  // Set speech rate (speed)
  utterance.rate = speed;

  // Set event handlers
  utterance.onstart = function() {
    // Mark TTS playback as started (audio is now playing)
    if (typeof window.setTtsPlaybackStarted === 'function') {
      window.setTtsPlaybackStarted(true);
      if (typeof window.checkAndHideSpinner === 'function') {
        window.checkAndHideSpinner();
      }
    }
  };

  utterance.onend = function() {
    // Remove Stop button highlight
    if (typeof removeStopButtonHighlight === 'function') {
      removeStopButtonHighlight();
    }

    // Note: Spinner is now hidden when playback STARTS, not when it completes
    // So we don't need to hide it here on onend event

    // Reset spinner to default state for other operations
    const endSpinner = $id("monadic-spinner");
    if (endSpinner) {
      const endSpan = endSpinner.querySelector("span");
      if (endSpan) endSpan.innerHTML = '<i class="fas fa-comment fa-pulse"></i> Starting';
    }

    if (typeof callback === 'function') callback(true);
  };

  utterance.onerror = function(event) {
    console.error('SpeechSynthesis error:', event);
    // Hide spinner on error - respect Auto Speech mode
    if (typeof window.checkAndHideSpinner === 'function') {
      if (typeof window.setTextResponseCompleted === 'function') {
        window.setTextResponseCompleted(true);
      }
      if (typeof window.setTtsPlaybackStarted === 'function') {
        window.setTtsPlaybackStarted(true);
      }
      window.checkAndHideSpinner();
    } else {
      const _spinnerEl = $id("monadic-spinner");
      $hide(_spinnerEl);
    }
    // Reset spinner to default state
    const errSpinner = $id("monadic-spinner");
    if (errSpinner) {
      const errSpan = errSpinner.querySelector("span");
      if (errSpan) errSpan.innerHTML = '<i class="fas fa-comment fa-pulse"></i> Starting';
    }
    
    if (typeof callback === 'function') callback(false);
  };
  
  // Start speaking
  window.speechSynthesis.speak(utterance);
  return true;
}

function ttsSpeak(text, callback) {
  // Get settings from UI
  const ttsProviderEl = $id("tts-provider");
  const ttsSpeedEl = $id("tts-speed");
  const provider = ttsProviderEl ? ttsProviderEl.value : "";
  const speed = ttsSpeedEl ? parseFloat(ttsSpeedEl.value) : 1.0;

  // Early returns for invalid conditions
  if (!text) {
    return false;
  }

  // A chat that hides words is not read aloud, in the browser either
  // (word-table.js).
  if (window.WordTable && typeof window.WordTable.isTainted === 'function' && window.WordTable.isTainted()) {
    return false;
  }
  
  // Use Web Speech API for webspeech provider
  if (provider === "webspeech") {
    // Initialize Web Speech API if not already initialized
    if (!webSpeechInitialized) {
      initWebSpeech();
    }
    
    // Double-check that high-quality voices are available
    const highQualityVoices = filterHighQualityVoices(webSpeechVoices);
    if (highQualityVoices.length === 0) {
      console.warn("No high-quality voices available. Falling back to cloud TTS.");
      // Auto-switch to cloud provider
      if (ttsProviderEl) {
        ttsProviderEl.value = "openai";
        $dispatch(ttsProviderEl, "change");
      }
      // Use new provider
      return ttsSpeak(text, callback);
    }
    
    return speakWithWebSpeech(text, speed, callback);
  }
  
  // Firefox check only for traditional TTS methods
  if (runningOnFirefox) {
    return false;
  }
  
  // For traditional TTS providers (OpenAI, ElevenLabs, Gemini, Mistral, Grok)
  const ttsVoiceEl = $id("tts-voice");
  const voice = ttsVoiceEl ? ttsVoiceEl.value : "";
  const elevenlabsEl = $id("elevenlabs-tts-voice");
  const elevenlabs_voice = elevenlabsEl ? elevenlabsEl.value : "";
  const geminiEl = $id("gemini-tts-voice");
  const gemini_voice = geminiEl ? geminiEl.value : "";
  const mistralEl = $id("mistral-tts-voice");
  const mistral_voice = mistralEl ? mistralEl.value : "";
  const grokEl = $id("grok-tts-voice");
  const grok_voice = grokEl ? grokEl.value : "";


  // aac gives a lower TTFA and a smaller payload than mp3 on OpenAI TTS.
  // Providers that don't accept aac fall back to mp3
  // server-side (see tts_utils.rb Mistral branch).
  let response_format = "aac";

  // Initialize audio
  audioInit();

  // Prepare voice data for sending
  const voiceData = {
    provider: provider,
    message: "TTS",
    text: text,
    voice: voice,
    elevenlabs_voice: elevenlabs_voice,
    gemini_voice: gemini_voice,
    mistral_voice: mistral_voice,
    grok_voice: grok_voice,
    response_format: response_format
  };

  // Add speed if it is defined and it is not 1.0
  if (speed && speed !== 1.0) {
    voiceData.speed = speed;
  }

  // TTS triggers cloud audio synthesis (provider-billed, latency-
  // bound). It is non-idempotent — replay would re-synthesize the
  // same text and emit a second audio stream the playback layer is
  // not prepared to handle. Default safeWsSend behavior (no queue,
  // fail-fast alert when non-OPEN) replaces the prior hand-rolled
  // OPEN guard + custom alert. If the send did not actually go out,
  // skip the audio queue clear / element setup so the playback
  // pipeline is not left waiting on chunks that will never arrive.
  const ttsSendResult = window.safeWsSend(voiceData);
  if (!ttsSendResult.sent) {
    return false;
  }

  // Clear the global queue for new TTS playback
  // IMPORTANT: Use clearAudioQueue() which properly clears the queue
  // without breaking the reference between window.globalAudioQueue and the local variable
  if (typeof clearAudioQueue === 'function') {
    clearAudioQueue();
  } else if (typeof window.globalAudioQueue !== 'undefined' && Array.isArray(window.globalAudioQueue)) {
    // Fallback: clear by setting length to 0 (preserves reference)
    window.globalAudioQueue.length = 0;
  }
  
  // Note: Don't reset audio elements here as it causes issues with ongoing playback
  // Just ensure we have a working audio element
  
  // Create or reuse audio element
  if (!window.audio || !window.audio.src) {
    // Only recreate if necessary
    window.audio = new Audio();
    
    // Re-initialize MediaSource if needed
    if (typeof initializeMediaSourceForAudio === 'function' && !window.basicAudioMode) {
      initializeMediaSourceForAudio();
    }
  }
  ttsAudio = window.audio;
  
  // For auto_speech, set flags to enable automatic playback
  if (stream) {
    window.autoPlayAudio = true;
    window.autoSpeechActive = true;
  }
  
  // For non-streaming TTS (play button), we need to manually start playback
  // after receiving the first audio chunk
  if (!stream) {
    // Set up event listener for when audio can play
    ttsAudio.oncanplay = function() {
      try {
        const playPromise = ttsAudio.play();
        if (playPromise !== undefined) {
          playPromise.catch((err) => {
            console.log("Error playing TTS audio:", err);
            // For user-initiated playback (play button), this should work
            // If it doesn't, show an alert
            if (err.name === 'NotAllowedError') {
              if (typeof setAlert === 'function') {
                const clickAudioText = getTranslation('ui.messages.clickToEnableAudio', 'Click anywhere to enable audio');
                setAlert(`<i class="fas fa-volume-up"></i> ${clickAudioText}`, 'info');
              }
            }
          });
        }
      } catch (e) {
        console.error("Error in TTS playback:", e);
      }
    };
  }
  
  // Return true to indicate success
  return true;
}

function ttsStop() {
  // Remove Stop button highlight (if function exists)
  if (typeof removeStopButtonHighlight === 'function') {
    removeStopButtonHighlight();
  }

  // CRITICAL: Stop ALL active audio elements first
  // This ensures all independently-created Audio elements are stopped
  if (typeof window.stopAllActiveAudio === 'function') {
    window.stopAllActiveAudio();
  }

  // Clear the global audio queue
  // IMPORTANT: Use clearAudioQueue() which properly clears the queue
  // without breaking the reference between window.globalAudioQueue and the local variable
  if (typeof clearAudioQueue === 'function') {
    clearAudioQueue();
  } else if (typeof window.globalAudioQueue !== 'undefined' && Array.isArray(window.globalAudioQueue)) {
    // Fallback: clear by setting length to 0 (preserves reference)
    window.globalAudioQueue.length = 0;
  }

  // Stop Web Speech API if active
  if (typeof window.speechSynthesis !== 'undefined') {
    try {
      window.speechSynthesis.cancel();
    } catch (e) {
      console.warn('Error stopping speech synthesis:', e);
    }
  }

  // Handle both ttsAudio and window.audio with a single function
  const stopAudioElement = (audio) => {
    if (audio) {
      try {
        audio.pause();
        
        // Cancel any queued audio tasks
        if (audio.srcObject) {
          audio.srcObject = null;
        }
        
        // Remove all event listeners
        audio.oncanplay = null;
        audio.onplay = null;
        audio.onended = null;
        audio.onerror = null;
        
        // Clear source and reload to free resources
        audio.src = "";
        audio.load();
      } catch (e) {
        console.warn('Error stopping audio element:', e);
      }
    }
  };
  
  // Stop both audio elements
  stopAudioElement(ttsAudio);
  stopAudioElement(window.audio);

  // Reset the audio queue if available
  if (typeof audioDataQueue !== 'undefined') {
    audioDataQueue = [];
  }

  // Clean up MediaSource and SourceBuffer
  try {
    if (typeof sourceBuffer !== 'undefined' && sourceBuffer) {
      if (typeof processAudioDataQueue === 'function') {
        sourceBuffer.removeEventListener('updateend', processAudioDataQueue);
      }
      sourceBuffer = null;
    }

    if (typeof mediaSource !== 'undefined' && mediaSource) {
      // Properly close MediaSource if possible
      if (mediaSource.readyState === 'open') {
        try {
          mediaSource.endOfStream();
        } catch (e) {
          console.warn('Error ending media source stream:', e);
        }
      }
      
      mediaSource = null;
      
      // Create a new MediaSource if possible
      if (typeof MediaSource !== 'undefined') {
        mediaSource = new MediaSource();
        mediaSource.addEventListener('sourceopen', () => {
          try {
            sourceBuffer = mediaSource.addSourceBuffer('audio/mpeg');
            if (typeof processAudioDataQueue === 'function') {
              sourceBuffer.addEventListener('updateend', processAudioDataQueue);
            }
          } catch (e) {
            console.warn('Error creating source buffer:', e);
          }
        });

        // Create a new audio element for playback
        ttsAudio = new Audio();
        ttsAudio.src = URL.createObjectURL(mediaSource);
        ttsAudio.load();
      } else {
        // For browsers without MediaSource support (like iOS Safari)
        ttsAudio = new Audio();
      }
    }
    
    // For macOS: suspend immediately and schedule close after inactivity
    if (audioCtx && audioCtx.state !== 'closed') {
      audioCtx.suspend().catch(err => console.warn('Error suspending AudioContext:', err));
    }
    scheduleAudioContextClose();
    
  } catch (e) {
    console.warn('Error in ttsStop:', e);
    // Fallback
    ttsAudio = new Audio();
  }
  
  // Clear any pending audio promises
  playPromise = null;

  // CRITICAL: Reset auto-play flags to prevent repeated playback
  // This ensures that canplay event handlers don't trigger playback after stop
  window.autoSpeechActive = false;
  window.autoPlayAudio = false;
}

// Clean up all audio resources (for app shutdown/page unload)
function cleanupAudioResources() {
  // Cancel any scheduled close timer (we're closing immediately)
  cancelAudioContextClose();

  // Call ttsStop first to clean up media sources
  ttsStop();

  // Cancel again (ttsStop schedules a close timer)
  cancelAudioContextClose();

  // Then close the AudioContext completely (not just suspend)
  if (audioCtx && audioCtx.state !== 'closed') {
    audioCtx.close().catch(err => console.warn('Error closing AudioContext:', err));
    audioCtx = null;
  }
}

// Export functions to window for browser environment
window.audioInit = audioInit;
window.ttsSpeak = ttsSpeak;
window.ttsStop = ttsStop;
window.initWebSpeech = initWebSpeech;
window.populateWebSpeechVoices = populateWebSpeechVoices;
window.resetAudioVariables = resetAudioVariables;
window.cleanupAudioResources = cleanupAudioResources;

// Support for Jest testing environment (CommonJS)
if (typeof module !== 'undefined' && module.exports) {
  module.exports = {
    audioInit,
    ttsSpeak,
    ttsStop,
    initWebSpeech,
    populateWebSpeechVoices,
    resetAudioVariables
  };
}
