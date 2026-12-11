const button = document.getElementById('capture');
const status = document.getElementById('status');
const NATIVE_HOST = 'com.jobapplicationtracker.bridge';

function escapeHtmlAttribute(value) {
  return String(value ?? '')
    .replace(/&/g, '&amp;')
    .replace(/"/g, '&quot;')
    .replace(/</g, '&lt;')
    .replace(/>/g, '&gt;');
}

function safeFileName(value) {
  return (value || 'Annonce')
    .normalize('NFD').replace(/[\u0300-\u036f]/g, '')
    .replace(/[^a-zA-Z0-9 _-]/g, '')
    .trim().replace(/[ _]+/g, '_').slice(0, 100) || 'Annonce';
}

async function waitForDownload(downloadId, timeoutMs = 60000) {
  const startedAt = Date.now();
  while (Date.now() - startedAt < timeoutMs) {
    const [download] = await chrome.downloads.search({ id: downloadId });
    if (download?.state === 'complete') return download;
    if (download?.state === 'interrupted') {
      throw new Error('Chrome a interrompu l’enregistrement du fichier HTML.');
    }
    await new Promise(resolve => setTimeout(resolve, 250));
  }
  throw new Error('Délai dépassé pendant l’enregistrement du fichier HTML.');
}

function sendToPowerShell(filePath) {
  return new Promise((resolve, reject) => {
    chrome.runtime.sendNativeMessage(
      NATIVE_HOST,
      { action: 'capture', path: filePath },
      response => {
        const error = chrome.runtime.lastError;
        if (error) {
          reject(new Error(error.message));
          return;
        }
        if (!response || response.status !== 'queued') {
          reject(new Error(response?.message || 'PowerShell n’a pas confirmé la réception de la capture.'));
          return;
        }
        resolve(response);
      }
    );
  });
}

button.addEventListener('click', async () => {
  button.disabled = true;
  status.textContent = 'Lecture de la page…';
  try {
    const [tab] = await chrome.tabs.query({ active: true, currentWindow: true });
    if (!tab?.id || !tab.url || !/^https?:/i.test(tab.url)) {
      throw new Error('Cette page ne peut pas être capturée (ouvrir une page HTTP ou HTTPS).');
    }

    const results = await chrome.scripting.executeScript({
      target: { tabId: tab.id },
      func: () => {
        // Serialize open Shadow DOM as Declarative Shadow DOM templates.
        // Closed shadow roots cannot be inspected by page scripts and are reported as a limitation.
        let shadowRootCount = 0;
        let removedScriptCount = 0;
        let removedPersonalFieldCount = 0;

        const sensitiveParameterPattern = /^(?:utilisateur|user(?:name|_?id)?|email(?:address)?|e-mail|mail|token|access_token|refresh_token|id_token|auth_token|oauth_token|oauth_verifier|code|session(?:_?id)?|sid|authorization|api[_-]?key|client[_-]?secret|password|passwd|secret|jwt|csrf(?:_?token)?|xsrf(?:_?token)?|phpsessid)$/i;

        function removeSensitiveParameters(parameters) {
          let removed = 0;
          for (const key of [...parameters.keys()]) {
            if (sensitiveParameterPattern.test(key)) {
              parameters.delete(key);
              removed++;
            }
          }
          removedPersonalFieldCount += removed;
          return removed;
        }

        function sanitizeUrl(value) {
          if (!value || !/^(https?:)?\//i.test(value)) return value;
          try {
            const url = new URL(value, location.href);

            // Never persist credentials embedded in URL userinfo.
            url.username = '';
            url.password = '';
            removeSensitiveParameters(url.searchParams);

            // Authentication providers may place parameters directly in the
            // fragment or after a route prefix such as #/callback?code=...
            const hashContent = url.hash.slice(1);
            const queryIndex = hashContent.indexOf('?');
            let fragmentPrefix = '';
            let fragmentQuery = null;

            if (queryIndex >= 0) {
              fragmentPrefix = hashContent.slice(0, queryIndex + 1);
              fragmentQuery = hashContent.slice(queryIndex + 1);
            } else if (/^(?:\?|[A-Za-z0-9_.-]+=)/.test(hashContent)) {
              fragmentPrefix = hashContent.startsWith('?') ? '?' : '';
              fragmentQuery = hashContent.startsWith('?') ? hashContent.slice(1) : hashContent;
            }

            if (fragmentQuery !== null) {
              const parameters = new URLSearchParams(fragmentQuery);
              if (removeSensitiveParameters(parameters) > 0) {
                const remaining = parameters.toString();
                if (remaining) {
                  url.hash = `#${fragmentPrefix}${remaining}`;
                } else {
                  url.hash = fragmentPrefix.replace(/\?$/, '') || '';
                }
              }
            }
            return url.href;
          } catch {
            const sensitiveKeys = 'utilisateur|user(?:name|_?id)?|email(?:address)?|e-mail|mail|token|access_token|refresh_token|id_token|auth_token|oauth_token|oauth_verifier|code|session(?:_?id)?|sid|authorization|api[_-]?key|client[_-]?secret|password|passwd|secret|jwt|csrf(?:_?token)?|xsrf(?:_?token)?|phpsessid';
            const fallbackPattern = new RegExp('([?&#](?:' + sensitiveKeys + ')=)[^&#\\\\s]*', 'gi');
            return value.replace(fallbackPattern, '$1[redacted]');
          }
        }
        function cleanCloneElement(source, clone) {
          for (const attr of [...clone.attributes]) {
            if (/^t:formdata$/i.test(attr.name) || /^on/i.test(attr.name)) {
              clone.removeAttribute(attr.name);
              if (/formdata/i.test(attr.name)) removedPersonalFieldCount++;
              continue;
            }
            if (/^(href|src|action|formaction|data-url)$/i.test(attr.name)) {
              const clean = sanitizeUrl(attr.value);
              if (clean !== attr.value) clone.setAttribute(attr.name, clean);
            }
          }
          const fieldName = `${source.getAttribute('name') || ''} ${source.id || ''} ${source.getAttribute('autocomplete') || ''}`;
          if (source.matches('input,textarea,select') && /(?:email|e-mail|utilisateur|username|user-name)/i.test(fieldName)) {
            removedPersonalFieldCount++;
            return false;
          }
          if (source instanceof HTMLInputElement) {
            clone.removeAttribute('value');
            clone.removeAttribute('checked');
            clone.removeAttribute('autocomplete');
          } else if (source instanceof HTMLTextAreaElement) {
            clone.textContent = '';
          } else if (source instanceof HTMLOptionElement) {
            clone.removeAttribute('selected');
          }
          return true;
        }

        function serializeNode(source) {
          if (source.nodeType === Node.ELEMENT_NODE && source.tagName === 'SCRIPT') {
            const type = (source.getAttribute('type') || '').toLowerCase();
            // Keep structured job data (inert JSON-LD); remove executable scripts.
            if (type !== 'application/ld+json') {
              removedScriptCount++;
              return null;
            }
          }
          const clone = source.cloneNode(false);
          if (source.nodeType === Node.ELEMENT_NODE && !cleanCloneElement(source, clone)) return null;

          if (source.nodeType === Node.ELEMENT_NODE && source.shadowRoot) {
            shadowRootCount++;
            const template = document.createElement('template');
            template.setAttribute('shadowrootmode', 'open');
            // Preserve constructed/adopted stylesheets which are not represented by <style> nodes.
            try {
              for (const sheet of source.shadowRoot.adoptedStyleSheets || []) {
                const style = document.createElement('style');
                style.setAttribute('data-jat-adopted-stylesheet', '');
                style.textContent = [...sheet.cssRules].map(rule => rule.cssText).join('\n');
                template.content.appendChild(style);
              }
            } catch { /* Cross-origin or inaccessible stylesheet: continue with remaining content. */ }
            for (const child of source.shadowRoot.childNodes) {
              const childClone = serializeNode(child);
              if (childClone) template.content.appendChild(childClone);
            }
            clone.appendChild(template);
          }

          for (const child of source.childNodes || []) {
            const childClone = serializeNode(child);
            if (childClone) clone.appendChild(childClone);
          }
          if (clone.nodeType === Node.TEXT_NODE) {
            clone.textContent = clone.textContent.replace(/([?&]utilisateur=)[^&\s]+/gi, '$1[redacted]');
          }
          return clone;
        }

        const serializedRoot = serializeNode(document.documentElement);
        const html = '<!DOCTYPE html>\n' + serializedRoot.outerHTML;
        const jsonLdScripts = [...serializedRoot.querySelectorAll('script[type="application/ld+json"]')];

        function countJobPostingTypes(value) {
          let count = 0;
          const visited = new Set();
          function visit(item) {
            if (!item || typeof item !== 'object' || visited.has(item)) return;
            visited.add(item);
            const types = Array.isArray(item['@type']) ? item['@type'] : [item['@type']];
            if (types.some(type => typeof type === 'string' && type.split(/[\/#]/).pop().toLowerCase() === 'jobposting')) count++;
            for (const child of Object.values(item)) {
              if (Array.isArray(child)) child.forEach(visit);
              else if (child && typeof child === 'object') visit(child);
            }
          }
          visit(value);
          return count;
        }

        let jobPostingCount = 0;
        let invalidJsonLdCount = 0;
        for (const node of jsonLdScripts) {
          const raw = node.textContent || '';
          if (!raw.trim()) continue;
          try { jobPostingCount += countJobPostingTypes(JSON.parse(raw)); }
          catch { invalidJsonLdCount++; }
        }
        return {
          html,
          url: sanitizeUrl(location.href),
          title: document.title || 'Annonce',
          capturedAt: new Date().toISOString(),
          jsonLdCount: jsonLdScripts.length,
          jobPostingCount,
          invalidJsonLdCount,
          shadowRootCount,
          removedScriptCount,
          removedPersonalFieldCount
        };
      }
    });

    const data = results?.[0]?.result;
    if (!data?.html) throw new Error('Impossible de récupérer le HTML de la page.');

    const metadata = '\n<meta name="jat-source-url" content="' + escapeHtmlAttribute(data.url) + '">' +
      '\n<meta name="jat-captured-at" content="' + escapeHtmlAttribute(data.capturedAt) + '">\n';
    let html = data.html;
    if (/<head(?:\s[^>]*)?>/i.test(html)) html = html.replace(/<head(?:\s[^>]*)?>/i, match => match + metadata);

    const blob = new Blob([html], { type: 'text/html;charset=utf-8' });
    const objectUrl = URL.createObjectURL(blob);
    const stamp = new Date().toISOString().replace(/[:.]/g, '-');
    const filename = `JobApplicationTracker/${safeFileName(data.title)}_${stamp}.html`;

    let downloadId;
    try {
      downloadId = await chrome.downloads.download({ url: objectUrl, filename, saveAs: false });
      await waitForDownload(downloadId);
    } finally {
      setTimeout(() => URL.revokeObjectURL(objectUrl), 60000);
    }

    const [download] = await chrome.downloads.search({ id: downloadId });
    if (!download?.filename) throw new Error('Le fichier a été téléchargé, mais son chemin local est introuvable.');

    let jsonLdStatus = `JSON-LD : ${data.jsonLdCount} bloc(s) | JobPosting : ${data.jobPostingCount}`;
    jsonLdStatus += `\nShadow DOM ouvert : ${data.shadowRootCount} | Scripts retirés : ${data.removedScriptCount} | Champs personnels retirés : ${data.removedPersonalFieldCount}`;
    if (data.invalidJsonLdCount > 0) jsonLdStatus += ` | JSON invalide : ${data.invalidJsonLdCount}`;
    if (data.jobPostingCount === 0) jsonLdStatus += ' (aucun bloc d’annonce structuré)';

    status.textContent = `Capture enregistrée.\nTitre : ${data.title}\n${jsonLdStatus}\nTransmission à JobApplicationTracker…`;
    try {
      const response = await sendToPowerShell(download.filename);
      status.textContent = `Capture enregistrée et transmise.\nTitre : ${data.title}\n${jsonLdStatus}\nPowerShell : ${response.status}\nFichier : ${download.filename}`;
    } catch (bridgeError) {
      status.textContent = `Capture enregistrée, mais non transmise à PowerShell.\n${bridgeError.message}\nVérifie que le Native Messaging Host est installé.\nFichier : ${download.filename}`;
    }
  } catch (error) {
    status.textContent = `Erreur : ${error.message || error}`;
  } finally {
    button.disabled = false;
  }
});
