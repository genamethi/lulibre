These are cut-down public API responses fetched on 2026-11-13, with only the
fields read by lulibre retained. They contain no records from a user library.
Tests replay these files and never contact the providers.

- arXiv Atom: https://export.arxiv.org/api/query?id_list=0704.0001,hep-th/9901001&max_results=2
- arXiv no match: https://export.arxiv.org/api/query?id_list=2401.99999&max_results=1
- Crossref: https://api.crossref.org/works/10.1038/nphys1170
- Crossref list: https://api.crossref.org/works?filter=doi:10.1038/nphys1170,doi:10.1038/nphys1171&rows=2
- Open Library: https://openlibrary.org/api/books?bibkeys=ISBN:9780980200447,ISBN:0385472579&format=json&jscmd=data
- OpenAlex: https://api.openalex.org/works/doi:10.1038/nphys1170
- zbMATH missing: https://api.zbmath.org/v1/document/_structured_search?page=0&results_per_page=1&DOI=10.0000/lulibre-missing-example
- zbMATH: https://api.zbmath.org/v1/document/_structured_search?page=0&results_per_page=1&arXiv%20ID=1012.6008

Contracts and usage rules: [Crossref filters](https://www.crossref.org/documentation/retrieve-metadata/rest-api/rest-api-filters/),
[Crossref access](https://www.crossref.org/documentation/retrieve-metadata/rest-api/access-and-authentication),
[Open Library Books API](https://openlibrary.org/dev/docs/api/books),
[Open Library usage](https://openlibrary.org/developers/api),
[zbMATH schema](https://api.zbmath.org/v1/openapi.json),
[OpenAlex works](https://docs.openalex.org/api-entities/works/get-a-single-work).

arXiv feed and usage contracts: [API manual](https://info.arxiv.org/help/api/user-manual.html), [API terms](https://info.arxiv.org/help/api/tou.html). Error-feed tests model the manual’s documented Atom error entry. The live no-match example returned an empty feed.
