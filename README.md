# Pandora

Unofficial repository based on Eclipse (upstream), formerly Luna, now Pandora. Contains bug fixes and new features. Some new bugs may appear.

# Architecture

Pandora is a native iOS app (Swift/SwiftUI, in `Luna/`). It is streaming-only: the tabs are Downloads, Search and Library, with no homepage and no local title database. Browsing and searching are driven by external catalogue services (TMDB-S and MyDubList-S), as described below; there is no in-app filtering. Detail pages use TMDB and AniList directly. Playback and downloads happen on-device, and sync is OneDrive-only. A small optional Vercel backend in `backend/` provides AI research and short-lived internet share links.

# Browsing

- Movies and TV Shows

TMDB is used for providing Full HD or preferably Ultra HD thumbnail regular poster with English titles.

Pandora sends its content and browsing preferences to TMDB-S and it performs all language, genre, year, age rating, rating , sorting and unofficial production filtering. By default documentary, talk shows, news, musicals, podcasts, content with episode or movie runtime below 20 minutes, content with unofficial production, content with rating below 6+, content with age rating below 13+ and content released before 1994 is excluded. Genre filtering uses OR logic. It excludes all content that is not in Spanish (Castellano or Latino) or English (native or dubbed).

It has 4 paths for verifying language availability.

1) Native English or Spanish language via TMDB
2) Spanish dub via Series Yonkin ( Movies and TV shows from multiple countries dubbed in Spanish)
3) Spanish dub via Doramaflix (For J-Drama, K-Drama and C-Drama)
4) Spanish dub via Language Reactor (for content in Netflix)

Title verified by either one of the paths is accepted as having Spanish dub.

Content that does not match my requirements or TMDB does not have info for the selected preferences is excluded.
After filtering it returns the results to the app. There is no in-app filtering.

For Upcoming content language and rating filtering is skipped. Only content with verified release year is fetched to the app.


- Anime

TMDB is used for providing Full HD or preferably Ultra HD thumbnail regular poster with English titles.

Pandora sends its content and browsing preferences to MyDubList-S and it performs all language, genre, year, age rating, rating, sorting and unofficial production exclusion filtering using TMDB and AniList metadata. By default hentai, yuri, yaoi, special and ovas, anime movies, content with unofficial production, episode runtime below 20 minutes, rating below 6+ and content released before 1994 is excluded. Genre filtering uses OR logic. It excludes all content that is not in Spanish (Castellano or Latino) or English dubbed.

Content that does not match my requirements or both TMDB and AniList do not have info for the selected preferences is excluded.
After filtering it returns the results to the app. There is no in-app filtering.

For Upcoming content language and rating filtering is skipped. Only content with verified release year is fetched to the app.

# Searching

The app sends the written title to both TMDB-S and MyDubList-S (when pressing the blue search button in keyboard) . They perform only runtime filter (content with runtime below 20 minutes is excluded), production (content with unofficial production is excluded), and language filtering ( content without Spanish or English native or dubbed audio is excluded) and return the results to the app. There is no in-app filtering.

# Detail Page

- Anime

Uses TMDB for title-less Full HD or preferably Ultra HD hero banner, genres, release year, rating, age rating, episodes (and their artwork), stills and trailers. Uses AniList for age ratings and AniMap for mapping anime seasons.

- TV Shows and Movies

Use TMDB for title-less Full HD or preferably Ultra HD hero banner, genres, release year, rating, age rating, episodes (and their artwork) ,seasons (and their artwork), stills and trailers.

