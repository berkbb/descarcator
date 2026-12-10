// SPDX-License-Identifier: GPL-3.0-only
// Descarcator for Chrome, Edge, Safari and Firefox (roadmap item 8): one menu item on links. A click hands the link to Descarcator
// through the app's own URL scheme, descarcator://add?url=<percent-encoded link>, which the browser gives to macOS after
// asking the user. The extension has no host permissions, no content scripts and no remote code, makes no network requests
// and uses no native messaging; Descarcator only fills its Add Links window and downloads nothing until the user clicks Add.
// Since item 141 a second item on selected text sends the links of the selection (descarcator://add?url=…&url=…): after the
// click only, activeTab lets the extension run its own selectedLinks function once in the clicked frame to read the href
// values the selection touches; addresses written in the selected text are sent as well.
"use strict";

const MENU_ID = "descarcator-download-link";
const SELECTION_MENU_ID = "descarcator-download-selection";
// Only http, https and ftp links are sent (magnet links open Descarcator by themselves).
const WEB_LINK_PATTERNS = ["http://*/*", "https://*/*"];
const LINK_PATTERNS = WEB_LINK_PATTERNS.concat(["ftp://*/*"]);
const ACCEPTED_LINK = /^(?:https?|ftp):\/\/\S/i;
// The longest link Descarcator accepts (LinkClassifier.maxLength, 64 KiB).
const MAX_LINK_LENGTH = 65536;
// The most links one address carries (LinkClassifier.maxLinks) and the longest address (BrowserLinkRequest.maxLength, 2 MiB).
const MAX_LINKS = 1000;
const MAX_ADDRESS_LENGTH = 2097152;
// Addresses written in selected text.
const TEXT_LINK = /(?:https?|ftp):\/\/[^\s<>"'`]+/gi;

function descarcatorAddress(link) {
  if (typeof link !== "string" || link.length > MAX_LINK_LENGTH || !ACCEPTED_LINK.test(link)) {
    return null;
  }
  return "descarcator://add?url=" + encodeURIComponent(link);
}

// The descarcator: address of the selection's links: accepted links only, each once, in order, within Descarcator's limits.
function selectionAddress(links) {
  const accepted = [];
  let address = "descarcator://add?";
  for (const link of links) {
    if (accepted.length >= MAX_LINKS) {
      break;
    }
    if (typeof link !== "string" || link.length > MAX_LINK_LENGTH || !ACCEPTED_LINK.test(link) || accepted.indexOf(link) >= 0) {
      continue;
    }
    const item = (accepted.length === 0 ? "" : "&") + "url=" + encodeURIComponent(link);
    if (address.length + item.length > MAX_ADDRESS_LENGTH) {
      break;
    }
    accepted.push(link);
    address += item;
  }
  return accepted.length === 0 ? null : address;
}

// Addresses written in selected text, without the punctuation that ends a sentence around them.
function linksInText(text) {
  const found = typeof text === "string" ? text.slice(0, MAX_ADDRESS_LENGTH).match(TEXT_LINK) || [] : [];
  return found.map((link) => link.replace(/[.,;:!?)\]}]+$/, ""));
}

// Runs once in the clicked frame, only after the user chose the selection item (activeTab): the href values of the links
// the selection touches, the link around a selection inside one link included. It reads nothing else and changes nothing.
function selectedLinks() {
  const found = [];
  const selection = window.getSelection();
  for (let index = 0; selection && index < selection.rangeCount && found.length < 1000; index += 1) {
    const range = selection.getRangeAt(index);
    const node = range.commonAncestorContainer;
    const element = node.nodeType === 1 ? node : node.parentElement;
    if (!element) {
      continue;
    }
    const around = element.closest("a[href]");
    if (around) {
      found.push(around.href);
    }
    for (const anchor of element.querySelectorAll("a[href]")) {
      if (found.length >= 1000) {
        break;
      }
      if (range.intersectsNode(anchor)) {
        found.push(anchor.href);
      }
    }
  }
  return found;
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
    chrome.contextMenus.create({
      id: SELECTION_MENU_ID,
      title: chrome.i18n.getMessage("menuDownloadSelection"),
      contexts: ["selection"]
    }, ignoreError);
  });
}

chrome.runtime.onInstalled.addListener(createMenu);
// Safari keeps an extension's menu items only while it runs, so the item is made again whenever the browser starts
// (Chrome and Edge keep it; removeAll first means it is never there twice).
if (chrome.runtime.onStartup) {
  chrome.runtime.onStartup.addListener(createMenu);
}

function hasTab(tab) {
  return Boolean(tab) && typeof tab.id === "number" && tab.id >= 0;
}

function openAddress(address, tab) {
  if (address === null) {
    return;
  }
  // A Manifest V3 service worker has no window or location to open an address with, so the clicked tab is pointed at the
  // descarcator: address. Chrome and Edge hand an external scheme to macOS after asking the user; the page stays where it
  // is because that navigation never commits.
  if (hasTab(tab)) {
    chrome.tabs.update(tab.id, { url: address }, ignoreError);
  } else {
    chrome.tabs.update({ url: address }, ignoreError);
  }
}

chrome.contextMenus.onClicked.addListener((info, tab) => {
  if (info.menuItemId === MENU_ID) {
    openAddress(descarcatorAddress(info.linkUrl), tab);
    return;
  }
  if (info.menuItemId !== SELECTION_MENU_ID) {
    return;
  }
  const written = linksInText(info.selectionText);
  // A page the extension may not read (the browser's own pages, the web store) or a browser without the scripting API:
  // only the addresses written in the selection.
  if (!hasTab(tab) || !chrome.scripting || typeof chrome.scripting.executeScript !== "function") {
    openAddress(selectionAddress(written), tab);
    return;
  }
  const target = { tabId: tab.id };
  if (typeof info.frameId === "number" && info.frameId >= 0) {
    target.frameIds = [info.frameId];
  }
  chrome.scripting.executeScript({ target: target, func: selectedLinks }, (results) => {
    ignoreError();
    let found = [];
    for (const result of Array.isArray(results) ? results : []) {
      if (result && Array.isArray(result.result)) {
        found = found.concat(result.result);
      }
    }
    openAddress(selectionAddress(found.concat(written)), tab);
  });
});
