#!/bin/zsh
# Runs the iOS link and restoration UI tests (DeepLinkUITests) with the help they need from
# outside the simulator: links sent with `simctl openurl`, and the app's process ended the way
# the system ends a suspended app. The local test server must be running. See docs/ios-app.md.
#
# usage: tools/ios-link-tests.sh <simulator-udid> [derived-data-path] [screenshot-folder]
set -u
U=$1
R=${0:A:h:h}
DERIVED=${2:-$R/macos/build}
SHOTS=${3:-}
STEPS=$(mktemp -d /tmp/cloudshelf-link-steps.XXXX)
SERVER=${CLOUDSHELF_UITEST_SERVER:-http://127.0.0.1:8791}
TOKEN="$(cat ${CLOUDSHELF_UITEST_TOKEN_FILE:-$R/.local/ios-dev/token})"
first() { curl -s -H "Authorization: Bearer $TOKEN" "$SERVER/api/v1/libraries/$1/items" | python3 -c "$2"; }
BOOK=$(first books "import json,sys; print([i['id'] for i in json.load(sys.stdin)['data']['items'] if any(f['name'].endswith('.epub') for f in i.get('files',[]))][0])")
TRACK=$(first music "import json,sys; print(json.load(sys.stdin)['data']['items'][0]['id'])")
GAME=$(first games "import json,sys; print(json.load(sys.stdin)['data']['items'][0]['id'])")
typeset -A links
links=(open-book "cloudshelf://open/$BOOK" app "cloudshelf://app" library "cloudshelf://library"
       open-game "cloudshelf://open/$GAME" open-track "cloudshelf://open/$TRACK" unknown "cloudshelf://settings")

# The tests write a file named after what they want and wait for `<name>.done`.
(
  while [ -d $STEPS ]; do
    for f in $STEPS/*(N.); do
      n=${f:t}
      [[ $n == *.done ]] && continue
      [ -e $f.done ] && continue
      # The name starts with a token of the test that asked, so no test sees another's answers.
      n=${n#*.}
      case $n in
        link-*) xcrun simctl openurl $U "${links[${n#link-}]}"; echo "sent ${links[${n#link-}]}";;
        hello) ;;
        kill-*) pkill -9 -f "$U/data/Containers/Bundle/Application/.*/CloudShelf.app/CloudShelf"; echo "ended the app"; sleep 1;;
      esac
      touch $f.done
    done
    sleep 0.5
  done
) &
cd $R/macos
TEST_RUNNER_LINK_STEPS=$STEPS TEST_RUNNER_WIDGET_SHOTS=$SHOTS xcodebuild -project CloudShelf.xcodeproj -scheme CloudShelfiOS \
  -destination "platform=iOS Simulator,id=$U" -derivedDataPath $DERIVED test -only-testing:CloudShelfiOSUITests/DeepLinkUITests 2>&1 \
  | grep -E "error:|Test Case|TEST (SUCC|FAIL)|^sent |^ended"
result=${pipestatus[1]}
rm -rf $STEPS
exit $result
