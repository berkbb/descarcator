// SPDX-License-Identifier: GPL-3.0-only
// Descarcator for Chrome, Edge and Safari (roadmap item 8): one menu item on links. A click hands the link to Descarcator
// through the app's own URL scheme, descarcator://add?url=<percent-encoded link>, which the browser gives to macOS after
// asking the user. The extension has no host permissions, no content scripts and no remote code, makes no network requests
// and uses no native messaging; Descarcator only fills its Add Links window and downloads nothing until the user clicks Add.
"use strict";

const MENU_ID = "descarcator-download-link";
// Only http, https and ftp links are sent (magnet links open Descarcator by themselves).
const WEB_LINK_PATTERNS = ["http://*/*", "https://*/*"];
const LINK_PATTERNS = WEB_LINK_PATTERNS.concat(["ftp://*/*"]);
const ACCEPTED_LINK = /^(?:https?|ftp):\/\/\S/i;
// The longest link Descarcator accepts (LinkClassifier.maxLength, 64 KiB).
const MAX_LINK_LENGTH = 65536;

function descarcatorAddress(link) {
  if (typeof link !== "string" || link.length > MAX_LINK_LENGTH || !ACCEPTED_LINK.test(link)) {
    return null;
  }
  return "descarcator://add?url=" + encodeURIComponent(link);
}

function ignoreError() {
  // Reading lastError marks it as handled (for example a tab that closed before the click arrived).
  return chrome.runtime.lastError;
}

function menuItem(patterns) {
  return {
    id: MENU_ID,
    title: chrome.i18n.getMessage("menuDownloadLink"),
    contexts: ["link"],
    targetUrlPatterns: patterns
  };
}

function createMenu() {
  chrome.contextMenus.removeAll(() => {
    ignoreError();
    chrome.contextMenus.create(menuItem(LINK_PATTERNS), () => {
      if (chrome.runtime.lastError) {
        // A browser that no longer accepts ftp:// patterns refuses the whole item: offer it on http and https links.
        chrome.contextMenus.create(menuItem(WEB_LINK_PATTERNS), ignoreError);
      }
    });
  });
}

chrome.runtime.onInstalled.addListener(createMenu);
// Safari keeps an extension's menu items only while it runs, so the item is made again whenever the browser starts
// (Chrome and Edge keep it; removeAll first means it is never there twice).
if (chrome.runtime.onStartup) {
  chrome.runtime.onStartup.addListener(createMenu);
}

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId !== MENU_ID) {
    return;
  }
  const address = descarcatorAddress(info.linkUrl);
  if (address === null) {
    return;
  }
  // A Manifest V3 service worker has no window or location to open an address with, so the clicked tab is pointed at the
  // descarcator: address. Chrome and Edge hand an external scheme to macOS after asking the user; the page stays where it
  // is because that navigation never commits.
  if (tab && typeof tab.id === "number" && tab.id >= 0) {
    chrome.tabs.update(tab.id, { url: address }, ignoreError);
  } else {
    chrome.tabs.update({ url: address }, ignoreError);
  }
});
