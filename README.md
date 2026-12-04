# TLDR for Safari

A Safari extension (Mac) that shows a short, text-only summary of the article on the current page. Click the TLDR
toolbar button; click again or press Esc to close. Articles split over several pages are read in full (it follows
"next page" links, `rel="next"`, numbered pagers and "view all" links on the same site, up to 10 pages). The summary
is written on this Mac by Apple Intelligence (FoundationModels); nothing is sent to a server and there is no key.

## Layout
- `Extension/Resources/` – the web extension: `manifest.json` (MV3), `background.js` (toolbar click -> inject;
  passes summarising requests to the native handler), `extract.js` (article text + multi-page collection),
  `content.js` (the panel).
- `Extension/SafariWebExtensionHandler.swift` – native side of each message.
- `Shared/Summarizer.swift` – the on-device model. The summary is prose: the thesis first, then the points that
  carry it, in 2 to 4 short paragraphs. The model reads about 5,000 words at once (8,192 tokens), so most articles
  are summarised in one pass ("whole"); a longer one is cut into sections ("split"), each gets prose notes ("part"),
  and the summary is written from the notes ("final").
- `App/TLDRApp.swift` – the container app (status + link to Safari's settings) and a test mode.
- `project.yml` – XcodeGen; team 3EP2R6597B, bundle ids `com.jnaina.tldr` / `com.jnaina.tldr.Extension`, macOS 26+.

## Build and install
    xcodegen generate
    xcodebuild -project TLDR.xcodeproj -scheme TLDR -configuration Release -derivedDataPath build -allowProvisioningUpdates build
    ditto build/Build/Products/Release/TLDR.app /Applications/TLDR.app && open /Applications/TLDR.app
Then in Safari: Settings > Extensions, tick TLDR. On first use on a site Safari asks whether TLDR may read the page.

## Test without Safari
    /Applications/TLDR.app/Contents/MacOS/TLDR -tldrTest <url>
Loads the page in WebKit, runs the extension's own `extract.js` and the same summariser, prints the result.

## Notes
- The reader picks the element whose paragraphs carry the most text, then widens to an ancestor while that adds real
  paragraphs: many sites (Politico) split one article over sibling blocks with adverts between them.
- Pages that string several articles together (the one you opened, then others tagged on below, e.g. The New
  Republic): only the main article is read. The main headline is the heading that matches the page title and the
  words in the address; another article starts at a later heading that sits in a parallel container (same tag and
  class, with its own text), or is dressed as a headline like the main one (a shared "headline"/"title" class, or a
  second h1) and is followed by real text. Shared styling classes alone do not count: on Politico a video box's h2
  shares "font-bold" with the h1 and once cut the article in half. On such pages a page-level rel="next" is ignored
  and only pager links inside the main article are followed. The panel says how many other articles were ignored.
- Navigation, sidebars, footers, captions and link lists are skipped. A trailing newsletter promo can slip through.
- The first version cut every article into 5,000-character pieces, took bullet notes on each and combined them
  into an overview plus bullet points. That listed facts without saying what the article argued. Reading the whole
  article in one pass, with instructions to state the thesis and then explain the supporting points, gave a far
  better summary from the same model (4 Dec 2026).
- `tokenCount` and `contextSize` need macOS 26.4; older systems fall back to an estimate and a 4,096-token window.
- A section the model declines is replaced by its first sentences so the summary still completes.
- The small model sometimes blurs who did what (e.g. listing someone who commented elsewhere among the people at
  a hearing). Check names against the article before quoting a summary.
