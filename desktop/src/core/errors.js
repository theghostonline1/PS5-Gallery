// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2026 theghostonline

/// Something that went wrong, in words for the person in front of the screen. `code` is for the program.
export class GalleryError extends Error {
  constructor(code, detail = '') {
    super(text(code, detail));
    this.code = code;
    this.detail = detail;
  }
}

const size = (n) => (n >= 1e9 ? `${(n / 1e9).toFixed(1)} GB` : `${Math.ceil(n / 1e6)} MB`);

function text(code, d) {
  switch (code) {
    case 'notfound': return "No PS5 found on this network. Check that it's on and its FTP server is running.";
    case 'unreachable': return `The PS5 at ${d} isn't answering. Check that it's on and its FTP server is running.`;
    case 'refused': return `The PS5 refused the request (${d}).`;
    case 'missing': return 'This one is no longer on the PS5.';
    case 'dropped': return 'The connection to the PS5 dropped.';
    case 'stalled': return "The PS5 answers, but its storage doesn't. If it stays like this, restart the PS5.";
    case 'cancelled': return 'Cancelled.';
    case 'unreadable': return `Couldn't read ${d}.`;
    case 'nospace': return `Not enough free space on this computer. About ${size(d)} is needed.`;
    case 'convert': return `Couldn't convert the video (${d}).`;
    case 'toolong': return "This clip is too long to fit in 10 MB. Pick another format, or a shorter clip.";
    default: return String(d || code);
  }
}

export const cancelled = () => new GalleryError('cancelled');
export const check = (signal) => { if (signal?.aborted) throw cancelled(); };
