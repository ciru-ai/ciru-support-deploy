import React, { StrictMode, useState } from 'react';
import { createRoot } from 'react-dom/client';
import Cubes from './components/Cubes.jsx';
import BlinkingSquares from './components/blinking-squares';
import './styles.css';

const platforms = {
  windows: {
    label: 'Windows',
    command: (code) => `$env:CIRU_SUPPORT_CODE='${code || 'ACCESS-CODE'}'; irm https://support.ciru.ai/start.ps1 | iex`,
    steps: [
      'Enter the access code from Ciru.',
      'Click Copy Command.',
      'Right-click the Windows Start button and choose Terminal (Admin).',
      'Paste the command and press Enter.'
    ],
    note: 'Keep the window open until Ciru confirms support is connected.'
  },
  macos: {
    label: 'macOS',
    command: (code) => `curl -fsSL https://support.ciru.ai/start-macos.sh | sudo bash -s -- '${code || 'ACCESS-CODE'}'`,
    steps: [
      'Enter the access code from Ciru.',
      'Click Copy Command.',
      'Open Terminal from Applications.',
      'Paste the command and press Return.'
    ],
    note: 'Enter the Mac password if prompted and keep Terminal open until Ciru confirms support is connected.'
  },
  linux: {
    label: 'Linux',
    command: () => `python3 -c 'import urllib.request; print(urllib.request.urlopen("https://support.ciru.ai/start-linux.sh", timeout=30).read().decode())' | sudo bash`,
    steps: [
      'Click Copy Command.',
      'Open Terminal and paste the command. Press Enter.',
      'Enter your password if asked. Type YES only if you want Ciru to have ongoing administrator access.',
      'Paste your Ciru code at the hidden prompt and press Enter.'
    ],
    note: 'Share the IP and SSH fingerprint with Ciru. Access continues after you close Terminal or restart your computer.'
  }
};

function detectPlatform() {
  const userAgentDataPlatform = navigator.userAgentData?.platform || '';
  const platform = userAgentDataPlatform || navigator.platform || '';
  const userAgent = navigator.userAgent || '';
  const value = `${platform} ${userAgent}`.toLowerCase();

  if (value.includes('mac')) {
    return 'macos';
  }

  if (value.includes('linux') || value.includes('x11')) {
    return 'linux';
  }

  return 'windows';
}

function normalizeAccessCode(value) {
  return value.toUpperCase().replace(/[^A-Z0-9-]/g, '').slice(0, 64);
}

async function copyText(text) {
  const textArea = document.createElement('textarea');
  textArea.value = text;
  textArea.setAttribute('readonly', '');
  textArea.style.position = 'fixed';
  textArea.style.opacity = '0';
  document.body.appendChild(textArea);
  textArea.focus();
  textArea.select();
  const copied = document.execCommand('copy');
  document.body.removeChild(textArea);

  if (copied) {
    return true;
  }

  try {
    await navigator.clipboard.writeText(text);
    return true;
  } catch {
    return false;
  }
}

function App() {
  const [platformKey, setPlatformKey] = useState(detectPlatform);
  const [accessCode, setAccessCode] = useState('');
  const [copyLabel, setCopyLabel] = useState('Copy Command');
  const platform = platforms[platformKey];
  const command = platform.command(accessCode);
  const canCopy = platformKey === 'linux' || Boolean(accessCode);

  async function handleCopy() {
    if (!canCopy) {
      return;
    }

    const copied = await copyText(command);
    setCopyLabel(copied ? 'Copied' : 'Copy failed');
    window.setTimeout(() => setCopyLabel('Copy Command'), 2200);
  }

  function handleAccessCodeChange(event) {
    setAccessCode(normalizeAccessCode(event.target.value));
    setCopyLabel('Copy Command');
  }

  function handlePlatformChange(nextPlatform) {
    setPlatformKey(nextPlatform);
    setCopyLabel('Copy Command');
  }

  return (
    <main className="support-page">
      <BlinkingSquares
        className="page-squares"
        direction="right"
        gridSize={48}
        squareColor="#14b8a6"
        backgroundColor="#f5f7f4"
        fadeStart={0.08}
        fadeEnd={0.96}
        falloff={2.2}
        squareSize={0.42}
        minBrightness={0.22}
        twinkleSpeed={0.68}
        twinkleStrength={0.55}
        intensity={1}
        opacity={0.58}
        dpr={1.25}
      />
      <section className="support-shell" aria-labelledby="page-title">
        <div className="brand">
          <img src="/assets/ciru-ai-emblem.png" alt="" />
          <div className="brand-name">Ciru</div>
        </div>

        <div className="support-layout">
          <div className="surface-glow" aria-hidden="true" />

          <div className="support-copy">
            <h1 id="page-title">Ciru Remote Support</h1>
            <div className="platform-tabs" aria-label="Operating system">
              {Object.entries(platforms).map(([key, option]) => (
                <button
                  type="button"
                  className={key === platformKey ? 'active' : ''}
                  aria-pressed={key === platformKey}
                  key={key}
                  onClick={() => handlePlatformChange(key)}
                >
                  {option.label}
                </button>
              ))}
            </div>

            {platformKey !== 'linux' && <label className="access-code-field">
              <span>Access Code</span>
              <input
                type="text"
                value={accessCode}
                onChange={handleAccessCodeChange}
                autoComplete="one-time-code"
                autoCapitalize="characters"
                spellCheck="false"
                placeholder="Enter code"
              />
            </label>}

            <ol>
              {platform.steps.map((step) => (
                <li key={step}>{step}</li>
              ))}
            </ol>

            <div className="copy-row">
              <code>{command}</code>
              <button type="button" onClick={handleCopy} disabled={!canCopy}>{copyLabel}</button>
            </div>

            <p className="note">{platform.note}</p>
            {platformKey === 'linux' && (
              <p className="remove-support">To disconnect and remove Ciru support, run this in Terminal.<strong>sudo ciru-support remove</strong></p>
            )}
          </div>

          <div className="support-visual" aria-hidden="true">
            <Cubes
              gridSize={7}
              maxAngle={52}
              radius={3}
              cellGap={8}
              borderStyle="1px solid rgba(248, 250, 252, 0.38)"
              faceColor="#15202b"
              rippleColor="#14b8a6"
              rippleSpeed={1.8}
              shadow="0 16px 28px rgba(15, 118, 110, 0.18)"
              autoAnimate={true}
              rippleOnClick={true}
            />
          </div>
        </div>
      </section>
    </main>
  );
}

createRoot(document.getElementById('root')).render(
  <StrictMode>
    <App />
  </StrictMode>
);
