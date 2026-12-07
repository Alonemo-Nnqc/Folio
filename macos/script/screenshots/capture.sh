#!/bin/zsh
# capture.sh <library> <out-dir> [scene…]: the README's and the website's Mac screenshots.
#
# Each scene opens a Debug build of Folio on a fresh copy of <library> (an APFS clone: instant, and the library itself
# is never touched) in a given state (launch-argument hooks, see macos/Folio/App/PreviewHooks.swift), lets Folio
# capture its front window as the screen shows it (-FolioPreviewWindowShot), and puts it on the wallpaper
# (compose.py): <out-dir>/<scene>.jpg and .webp. A scene whose window isn't ready, or isn't in front and active, is
# tried again (up to three times; the last try takes the window as it is). Scenes ending in -bare (not in the default
# set) give the window alone, without wallpaper or shadow: <out-dir>/<scene>.webp, for the website.
# FOLIO_LANG=en gives the English interface (README.en.md). Quit any other Folio first: they share one window list.
set -e
here=${0:A:h}
library=${1:A}; out=${2:A}; shift 2
app=${FOLIO_APP:-$here/../../build/DerivedData/Build/Products/Debug/Folio.app}
mkdir -p $out
language=()
[[ $FOLIO_LANG == en ]] && language=(-AppleLanguages '(en)')
work=$(mktemp -d -t folio-shots)
trap 'pkill -f "FolioLibraryPath $work" 2>/dev/null; rm -rf $work' EXIT

scene() {
  local name=$1 delay=$2; shift 2
  local try
  for try in 1 2 3; do
    pkill -f "FolioLibraryPath $work" 2>/dev/null || true
    sleep 1
    rm -rf $work/library && cp -cR $library $work/library
    rm -f $out/$name.png
    local strict=(-FolioPreviewWindowShotActive YES)
    (( try == 3 )) && strict=()
    open -n $app --args $language -FolioLibraryPath $work/library -ApplePersistenceIgnoreState YES \
      -FolioPreviewAppearance dark -FolioPreviewVersion 1.7.0 -NSQuitAlwaysKeepsWindows NO -reopenReaderTabs NO \
      -FolioPreviewSnapshotDelay $delay -FolioPreviewWindowShot $out/$name.png $strict "$@"
    for i in {1..$(( delay + 6 ))}; do sleep 1; [[ -s $out/$name.png ]] && break; done
    sleep 1
    pkill -f "FolioLibraryPath $work" 2>/dev/null || true
    [[ -s $out/$name.png ]] && break
    echo "$name: not ready, trying again"
  done
  [[ -s $out/$name.png ]] || { echo "$name: no capture"; return 1; }
  if [[ $name == *-bare ]]; then
    python3 $here/compose.py $out/$name.png $out/$name.webp --bare
  else
    python3 $here/compose.py $out/$name.png $out/$name.jpg
    python3 $here/compose.py $out/$name.png $out/$name.webp
  fi
  echo "$name ✓"
}

all=(library reader chat canvas parallel settings)
open_panel=(-floatingInspectorOpen.FolioReaderSplit '<true/>')
closed_panel=(-floatingInspectorOpen.FolioReaderSplit '<false/>')
# In the chat's transcript: once the figure tour's figure is cut, drawn and its boxes found, keep it at the top of the
# panel (later layout passes move it), or open it on its canvas.
pin_figure="void (function wait() { const f = document.querySelector('.folio-figure'); if (f && f.querySelector('img') && f.querySelector('.figure-overlay .part')) { let n = 0; const keep = setInterval(() => { f.scrollIntoView({block: 'start'}); if (++n > 40) clearInterval(keep); }, 250); } else { setTimeout(wait, 300); } })()"
expand_figure="void setTimeout(function expand() { const b = document.querySelector('.folio-figure .figure-expand'); if (b && document.querySelector('.folio-figure .figure-overlay .part')) { b.click(); } else { setTimeout(expand, 500); } }, 2500)"
for name in ${@:-$all}; do
  case $name in
    library)  scene library 7 -FolioPreviewScope "group:视网膜血管分割" -FolioPreviewSelect "Dual-level Adapter" -FolioPreviewTab metadata \
                -FolioPreviewFocusedSelection YES -FolioPreviewShowInspector YES ;;
    reader)   scene reader 9 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar annotations -FolioPreviewAnnotations note $closed_panel ;;
    chat)     scene chat 13 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewChatLast YES $open_panel -floatingInspectorWidth 500 \
                -FolioPreviewChatEval $pin_figure ;;
    canvas)   scene canvas 15 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewChatLast YES $open_panel \
                -FolioPreviewChatEval $expand_figure -FolioPreviewWindowShotTitle Figure ;;
    parallel) scene parallel 9 -FolioPreviewOpenReader "TopoTTA" -FolioPreviewParallel YES $closed_panel -rememberReadingPosition NO ;;
    settings) scene settings 6 -FolioPreviewSettings translation ;;
    ai-bare)  scene ai-bare 7 -FolioPreviewSettings ai -FolioPreviewCLIPath /Applications/Folio.app/Contents/MacOS/folio-cli ;;
  esac
done
