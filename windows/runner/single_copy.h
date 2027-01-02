#ifndef RUNNER_SINGLE_COPY_H_
#define RUNNER_SINGLE_COPY_H_

// Two copies of the app would share one WebView2 profile, which leaves the page
// of the later one blank, and write over each other's settings and downloads.
// Returns false when this copy must not start: the one already running is then
// in front, or the user was told why there is nothing to see.
bool OnlyCopy(const wchar_t* title);

#endif  // RUNNER_SINGLE_COPY_H_
