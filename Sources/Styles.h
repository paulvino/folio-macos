// Folio reflow defaults. Leave line height, contrast and paragraph alignment to the reader.
static NSString *const baseStyle =
    @"img, svg { max-width: 100%; }\n"
    @"body.folio-cover { margin: 0; padding: 0; text-align: center; }\n"
    @".folio-cover img { max-height: 100%; width: auto; height: auto; }\n"
    @".folio-unavailable { font-style: italic; }\n";

static NSString *const readingStyle =
    @"@page { margin: 5pt 0; }\n"
    @"body.folio-reading { padding: 0; margin: 0 5pt; font: 1em serif; }\n"
    @".folio-ao3 #chapters, .folio-ao3 .userstuff { padding: 0; font-family: serif; margin: 1em 0; }\n"
    @".folio-reading img { height: auto; }\n"
    @".folio-ao3 .byline, .folio-ao3 .meta h1 { text-align: center; }\n"
    @".folio-ao3 .heading, .folio-ao3 .toc-heading { text-align: center; font-size: 140%; "
    @"margin: 1em 0 0.75em; font-weight: bold; page-break-after: avoid; }\n"
    @".folio-ao3 dt { font-weight: bold; }\n"
    @".folio-ao3 dd { margin-left: 1em; }\n"
    @".folio-reading pre { white-space: pre-wrap; }\n";
