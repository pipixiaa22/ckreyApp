// Only a fresh, one-use ticket issued by the desktop app can start an import.
if (/^#mange-[0-9A-F-]{36}$/.test(location.hash)) {
  chrome.runtime.sendMessage({ticket: location.hash.slice(7)});
}
if (/^#mange-film-[0-9A-F-]{36}\/[0-9A-F-]{36}$/.test(location.hash)) {
  chrome.runtime.sendMessage({film: location.hash.slice("#mange-film-".length)});
}
