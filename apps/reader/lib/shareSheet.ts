// A chunk of its own, which the web never loads (`share.ts`). Named here, not
// `import("nsh-extra")`: a native module loaded whole needs a page whose
// Content-Security-Policy allows inline scripts.
export { Share } from "nsh-extra";
