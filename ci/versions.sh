# Tool versions, as "url sha256"
AMXX_DROP=https://www.amxmodx.org/amxxdrop
case "${PLATFORM:=linux} ${AMXX:=1.9}" in
	"linux 1.9") AMXX_PKG="$AMXX_DROP/1.9/amxmodx-1.9.0-git5294-base-linux.tar.gz b9467a63aa92fc22330c06817d9059c4462abc3ecb50d39538dda21c8f27bd58" ;;
	"linux 1.10") AMXX_PKG="$AMXX_DROP/1.10/amxmodx-1.10.0-git5491-base-linux.tar.gz 7f99cd07651eeaed15280ea99948b06798157ea96a4be3698919666f59a6c392" ;;
	"windows 1.9") AMXX_PKG="$AMXX_DROP/1.9/amxmodx-1.9.0-git5294-base-windows.zip 71b085eb46279aacb0edbe752083f5b4c97629cf1d635fb0b7afd51e5de444d2" ;;
	"windows 1.10") AMXX_PKG="$AMXX_DROP/1.10/amxmodx-1.10.0-git5491-base-windows.zip 31187b0cfd06ef8b6a39a68fd3bfb0212d4806003d378e315ec41b3ebfe43947" ;;
	*) echo "Unknown platform or AMX Mod X version: $PLATFORM $AMXX" >&2; exit 1 ;;
esac

GH=https://github.com/rehlds
REHLDS_PKG="$GH/ReHLDS/releases/download/3.15.0.896/rehlds-bin-3.15.0.896.zip 997baeb7ef3842dab3e034d82dc651ebfe560c23b158adce660a6b97976b4e2b"
REGAMEDLL_PKG="$GH/ReGameDLL_CS/releases/download/5.30.0.814/regamedll-bin-5.30.0.814.zip 457f5c96a4d10280fcad47f106cbd5be86363a47df1ccab91c514e9d1bc6fd18"
METAMOD_PKG="$GH/Metamod-R/releases/download/1.3.0.149/metamod-bin-1.3.0.149.zip ede7f59c4e0220afe8c02aa348a130cce527f87d36ffdb674e37a501ce57be94"

EASYHTTP=https://github.com/Next21Team/AmxxEasyHttp/releases/download/1.5.0/AmxxEasyHttp-1.5.0
case "$PLATFORM" in
	linux) EASYHTTP_PKG="$EASYHTTP-linux-i386.zip be2cbcf41c61d1efc6edda8f16f093a7c990e53e079f1754a05e18a90015339a" ;;
	windows) EASYHTTP_PKG="$EASYHTTP-windows-win32.zip e1437235389b0dec8504d0640ed7aca806996d665bf146f1783945a5d0631322" ;;
esac
