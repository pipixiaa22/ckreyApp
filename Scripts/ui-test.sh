#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
dir=$(mktemp -d "$PWD/.build/tour.XXXXXXXX")
echo "$dir"
if [[ "${2:-}" == "--reduced" ]]; then export MANGA_STUDIO_TEST_REDUCED=1; fi
if [[ "${1:-}" == "--english" || "${1:-}" == "--apple-translation" ]]; then
  if [[ "$1" == "--apple-translation" ]]; then export MANGA_STUDIO_APPLE_TRANSLATION=1; fi
  cp "Examples/望潮岬 · 视频工作台.sbe" "$dir/english.sbe"
  export MANGA_STUDIO_ENGLISH_CHECK=1
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--guide" ]]; then
  export MANGA_GUIDE_RUN="$(uuidgen)"
  export MANGA_STUDIO_INPUT_CHECK=1
  for phase in first reopen; do
    mkdir "$dir/$phase"
    MANGA_GUIDE_PHASE="$phase" MANGA_STUDIO_TEST_ROOT="$dir/$phase" MANGA_STUDIO_UI_CHECK=1 \
      .build/Build/Products/Debug/漫格.app/Contents/MacOS/漫格
    cat "$dir/$phase/result.txt"
    test "$(cat "$dir/$phase/result.txt")" = ok
  done
  exit 0
elif [[ "${1:-}" == "--post" ]]; then
  export MANGA_STUDIO_EXPORT_CHECK=1
  export MANGA_STUDIO_POST_CHECK=1
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--recovery" ]]; then
  mkdir -p "$dir/fixtures"
  cp "Examples/望潮岬 · 十二页漫画.sbe" "$dir/fixtures/workflow.sbe"
  MANGA_RECOVERY_RUN=$(uuidgen)
  export MANGA_RECOVERY_RUN
  for phase in interrupt resume clean; do
    MANGA_RECOVERY_PHASE="$phase" MANGA_STUDIO_TEST_ROOT="$dir" MANGA_STUDIO_UI_CHECK=1 \
      .build/Build/Products/Debug/漫格.app/Contents/MacOS/漫格
    if [[ "$phase" == interrupt ]]; then test -s "$dir/page.txt"; else test "$(cat "$dir/$phase.txt")" = ok; fi
  done
  exit 0
elif [[ "${1:-}" == "--updates" || "${1:-}" == "--update-preview" ]]; then
  export MANGA_STUDIO_UPDATES_CHECK=1
  if [[ "${1:-}" == "--update-preview" ]]; then
    export MANGA_UPDATE_PREVIEW=1
    export MANGA_STUDIO_INPUT_CHECK=1
  fi
elif [[ "${1:-}" == "--shapes" ]]; then
  mkdir -p "$dir/fixtures"
  cp "Examples/望潮岬 · 十二页漫画.sbe" "$dir/fixtures/workflow.sbe"
  export MANGA_STUDIO_SHAPE_CHECK=1
  MANGA_SHAPE_RUN=$(uuidgen)
  export MANGA_SHAPE_RUN
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--polish" ]]; then
  mkdir -p "$dir/fixtures"
  cp "Examples/望潮岬 · 十二页漫画.sbe" "$dir/fixtures/workflow.sbe"
  export MANGA_POLISH_CHECK=1
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--film" ]]; then
  mkdir -p "$dir/fixtures"
  cp "Examples/望潮岬 · 十二页漫画.sbe" "$dir/fixtures/workflow.sbe"
  export MANGA_STUDIO_FILM_CHECK=1
elif [[ "${1:-}" == "--workflow" ]]; then
  mkdir -p "$dir/fixtures"
  cp "Examples/望潮岬 · 十二页漫画.sbe" "$dir/fixtures/workflow.sbe"
  export MANGA_STUDIO_BOOK_CHECK=1
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--navigation" ]]; then
  export MANGA_STUDIO_NAV_CHECK=1
  export MANGA_STUDIO_INPUT_CHECK=1
elif [[ "${1:-}" == "--input" ]]; then
  export MANGA_STUDIO_INPUT_CHECK=1
else
  mkdir -p "$dir/fixtures"
  cp Examples/Single/*.sbe "$dir/fixtures/"
  if command -v ffmpeg >/dev/null; then
    ffmpeg -v error -f lavfi -i testsrc2=size=320x180:rate=24:duration=2 -c:v libx264 "$dir/fixtures/sample.mp4"
  fi
fi
app="$PWD/.build/Build/Products/Debug/漫格.app"
if [[ "${1:-}" == "--film" && "${MANGA_LOCAL_VOICE:-}" == speech ]]; then
  # LaunchServices attributes the literal Speech usage description and
  # permission prompt to the app bundle instead of the calling terminal.
  open -n -W --env MANGA_STUDIO_TEST_ROOT="$dir" --env MANGA_STUDIO_UI_CHECK=1 \
    --env MANGA_STUDIO_FILM_CHECK=1 --env MANGA_LOCAL_VOICE=speech \
    --env MANGA_STUDIO_TEST_REDUCED="${MANGA_STUDIO_TEST_REDUCED:-0}" \
    --stdout "$dir/speech.log" --stderr "$dir/speech-errors.log" "$app" \
    --args -library-sidebar-visible YES -library-sidebar-width 210
  cat "$dir/speech.log"
else
  MANGA_STUDIO_TEST_ROOT="$dir" MANGA_STUDIO_UI_CHECK=1 "$app/Contents/MacOS/漫格" \
    -library-sidebar-visible YES -library-sidebar-width 210
fi
cat "$dir/result.txt"
test "$(cat "$dir/result.txt")" = ok
if [[ "${1:-}" == "--shapes" ]]; then
  # A fresh process and library share only this run's isolated preference suite.
  mkdir "$dir/reopen"
  MANGA_STUDIO_TEST_ROOT="$dir/reopen" MANGA_STUDIO_UI_CHECK=1 MANGA_SHAPE_REOPEN=1 \
    .build/Build/Products/Debug/漫格.app/Contents/MacOS/漫格
  test "$(cat "$dir/reopen/result.txt")" = ok
fi
