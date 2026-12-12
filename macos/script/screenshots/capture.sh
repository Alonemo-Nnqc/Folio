#!/bin/zsh
# capture.sh <library> <out-dir> [scene…]: the README's, the website's and the user guide's Mac screenshots.
#
# Each scene opens a Debug build of Folio on a fresh copy of <library> (an APFS clone: instant, and the library itself
# is never touched) in a given state (launch-argument hooks, see macos/Folio/App/PreviewHooks.swift), lets Folio
# capture its front window as the screen shows it, with its sheet or popover (-FolioPreviewWindowShot), and puts it on
# the wallpaper (compose.py): <out-dir>/<scene>.jpg and .webp. A scene whose window isn't ready, or isn't in front and
# active, is tried again (up to three times; the last try takes the window as it is).
#
# Light appearance, the right panel beside the list (not floating). FOLIO_LANG=en gives the English interface.
# The import-* scenes need FOLIO_IMPORT_LIBRARY (the library without the paper dropped in) and FOLIO_IMPORT_PDF (that
# paper's PDF). Quit any other Folio first: they share one window list. Folio's preferences are shared too, so they are
# saved before and put back after.
set -e
here=${0:A:h}
library=${1:A}; out=${2:A}; shift 2
app=${FOLIO_APP:-$here/../../build/DerivedData/Build/Products/Debug/Folio.app}
mkdir -p $out
language=()
[[ $FOLIO_LANG == en ]] && language=(-AppleLanguages '(en)')
work=$(mktemp -d -t folio-shots)
defaults export com.nnqc.folio $work/preferences.plist 2>/dev/null || true
# On the way out: once the last Folio started here has quit (it writes its preferences as it goes), put the saved ones
# back. A function, so `set -e` can't stop it halfway (pkill fails when nothing is left to quit).
finish() {
  pkill -f "FolioLibraryPath $work" 2>/dev/null || true
  local i
  for i in {1..50}; do pgrep -f "FolioLibraryPath $work" >/dev/null || break; sleep 0.2; done
  [[ -s $work/preferences.plist ]] && defaults import com.nnqc.folio $work/preferences.plist || true
  rm -rf $work
}
trap finish EXIT

# scene <name> <delay> [launch arguments…]; `appearance=dark` and `source=<library>` before it change those.
scene() {
  local name=$1 delay=$2; shift 2
  local try
  for try in 1 2 3; do
    pkill -f "FolioLibraryPath $work" 2>/dev/null || true
    sleep 1
    rm -rf $work/library && cp -cR ${source:-$library} $work/library
    rm -f $out/$name.png
    local strict=(-FolioPreviewWindowShotActive YES)
    (( try == 3 )) && strict=()
    open -n $app --args $language -FolioLibraryPath $work/library -ApplePersistenceIgnoreState YES \
      -FolioPreviewAppearance ${appearance:-light} -FolioPreviewVersion 2.0.1 -NSQuitAlwaysKeepsWindows NO -reopenReaderTabs NO \
      -inspectorFloating '<false/>' -rememberReadingPosition NO -NSInitialToolTipDelay 600000 -autoTranslateImports '<false/>' \
      -FolioPreviewSnapshotDelay $delay -FolioPreviewWindowShot $out/$name.png $strict "$@"
    for i in {1..$(( ${delay%.*} + 6 ))}; do sleep 1; [[ -s $out/$name.png ]] && break; done
    sleep 1
    pkill -f "FolioLibraryPath $work" 2>/dev/null || true
    [[ -s $out/$name.png ]] && break
    echo "$name: not ready, trying again"
  done
  [[ -s $out/$name.png ]] || { echo "$name: no capture"; return 1; }
  python3 $here/compose.py $out/$name.png $out/$name.jpg
  python3 $here/compose.py $out/$name.png $out/$name.webp
  echo "$name ✓"
}

all=(library library-dark import-before import-drop import-progress import-done import-selected tag search reader chat canvas
     parallel glossary translate-sheet selection edit settings ai)
# In the chat's transcript: once the figure tour's figure is cut, drawn and its boxes found, keep it at the top of the
# panel (later layout passes move it), or open it on its canvas.
pin_figure="void (function wait() { const f = document.querySelector('.folio-figure'); if (f && f.querySelector('img') && f.querySelector('.figure-overlay .part')) { let n = 0; const keep = setInterval(() => { f.scrollIntoView({block: 'start'}); if (++n > 40) clearInterval(keep); }, 250); } else { setTimeout(wait, 300); } })()"
expand_figure="void setTimeout(function expand() { const b = document.querySelector('.folio-figure .figure-expand'); if (b && document.querySelector('.folio-figure .figure-overlay .part')) { b.click(); } else { setTimeout(expand, 500); } }, 2500)"
vessels=(-FolioPreviewScope "group:视网膜血管分割" -FolioPreviewSelect "Dual-level Adapter" -FolioPreviewTab metadata -FolioPreviewShowInspector YES)
dropped=(-FolioPreviewScope all -FolioPreviewSimulateDrop "$FOLIO_IMPORT_PDF")
for name in ${@:-$all}; do
  case $name in
    library)         scene library 7 $vessels ;;
    library-dark)    appearance=dark scene library-dark 7 $vessels ;;
    import-before)   source=$FOLIO_IMPORT_LIBRARY scene import-before 6 -FolioPreviewScope all ;;
    import-drop)     source=$FOLIO_IMPORT_LIBRARY scene import-drop 6 -FolioPreviewScope all -FolioPreviewDrop 1 ;;
    import-progress) source=$FOLIO_IMPORT_LIBRARY scene import-progress 2 $dropped ;;
    import-done)     source=$FOLIO_IMPORT_LIBRARY scene import-done 12 $dropped ;;
    import-selected) source=$FOLIO_IMPORT_LIBRARY scene import-selected 13 $dropped -FolioPreviewSelectDropped YES -FolioPreviewTab metadata ;;
    tag)             scene tag 7 -FolioPreviewScope "tag:损失函数" -FolioPreviewSelect "Skeleton Recall" -FolioPreviewTab metadata ;;
    search)          scene search 7 -FolioPreviewScope all -FolioPreviewSearch topology ;;
    reader)          scene reader 9 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar annotations -FolioPreviewAnnotations note \
                       -FolioPreviewReaderInspector closed ;;
    markup)          scene markup 9 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar hidden -FolioPreviewReaderInspector closed \
                       -ReaderMarkupBarShown YES -FolioPreviewTool ${FOLIO_TOOL:-highlight} ;;
    chat)            scene chat 13 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar hidden -FolioPreviewChatLast YES -FolioPreviewReaderInspector 560 \
                       -FolioPreviewChatEval $pin_figure ;;
    canvas)          scene canvas 15 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewChatLast YES -FolioPreviewReaderInspector 560 \
                       -FolioPreviewChatEval $expand_figure -FolioPreviewWindowShotTitle Figure ;;
    parallel)        scene parallel 9 -FolioPreviewOpenReader "TopoTTA" -FolioPreviewParallel YES -FolioPreviewReaderSidebar hidden -FolioPreviewReaderInspector closed ;;
    glossary)        scene glossary 7 -FolioPreviewSettings translation -FolioPreviewGlossary YES ;;
    translate-sheet) scene translate-sheet 7 $vessels -FolioPreviewSheet translate ;;
    selection)       scene selection 25 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar hidden -FolioPreviewReaderInspector closed \
                       -FolioPreviewSelectionTranslate "Furthermore, their…cross-domain generalization" ;;
    edit)            scene edit 9 -FolioPreviewOpenReader "TopoTTA" -FolioPreviewOpenTranslation YES -FolioPreviewReaderSidebar hidden -FolioPreviewReaderInspector closed \
                       -FolioPreviewEditText "但域偏移" -FolioPreviewEditPage 1 -FolioPreviewEditType "（domain shift）" ;;
    settings)        scene settings 6 -FolioPreviewSettings translation ;;
    chat-new)        scene chat-new 9 -FolioPreviewOpenReader "Dual-level Adapter" -FolioPreviewReaderSidebar hidden -FolioPreviewChat new -FolioPreviewReaderInspector 460 ;;
    library-chat)    scene library-chat 7 $vessels -FolioPreviewTab chat ;;
    onboarding)      scene onboarding-${FOLIO_STEP:-welcome} 5 -FolioPreviewOnboarding ${FOLIO_STEP:-welcome} ;;
    ai)              scene ai 7 -FolioPreviewSettings ai -FolioPreviewCLIPath /Applications/Folio.app/Contents/MacOS/folio-cli ;;
  esac
done
