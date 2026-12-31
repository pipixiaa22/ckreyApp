"use strict";

// A native-host reply contains at most 512 KiB. Keep argument lists short;
// every encoded piece except the final one must end on a three-byte boundary.
function encodeBytes(bytes) {
  if (typeof bytes.toBase64 === "function") return bytes.toBase64();
  const pieces = [];
  for (let i = 0; i < bytes.length; i += 24576) {
    pieces.push(btoa(String.fromCharCode(...bytes.subarray(i, i + 24576))));
  }
  return pieces.join("");
}

function decodeBytes(text) {
  if (typeof Uint8Array.fromBase64 === "function") return Uint8Array.fromBase64(text);
  const binary = atob(text);
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; ++i) bytes[i] = binary.charCodeAt(i);
  return bytes;
}
