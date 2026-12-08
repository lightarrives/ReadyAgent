package app

import (
	"context"
	"os/exec"
	"strings"
	"syscall"
	"unsafe"
)

var (
	wbUser32        = syscall.NewLazyDLL("user32.dll")
	wbEnumWindows   = wbUser32.NewProc("EnumWindows")
	wbGetClassName  = wbUser32.NewProc("GetClassNameW")
	wbGetWindowText = wbUser32.NewProc("GetWindowTextW")
	wbGetWindowPID  = wbUser32.NewProc("GetWindowThreadProcessId")
	wbIsIconic      = wbUser32.NewProc("IsIconic")
	wbShowWindow    = wbUser32.NewProc("ShowWindowAsync")
	wbSetForeground = wbUser32.NewProc("SetForegroundWindow")
	wbProcessPath   = syscall.NewLazyDLL("kernel32.dll").NewProc("QueryFullProcessImageNameW")
	wbEnumCallback  = syscall.NewCallback(findWorkBuddyWindow)
)

type workBuddyWindowSearch struct {
	path   string
	window uintptr
}

// WorkBuddy may leave its existing Electron window hidden in the tray when
// another instance starts. Only restore a main window owned by the executable
// we just verified (other Electron apps use the same window class).
func findWorkBuddyWindow(hwnd uintptr, search *workBuddyWindowSearch) uintptr {
	var title, class [256]uint16
	wbGetClassName.Call(hwnd, uintptr(unsafe.Pointer(&class[0])), uintptr(len(class)))
	if syscall.UTF16ToString(class[:]) != "Chrome_WidgetWin_1" {
		return 1
	}
	wbGetWindowText.Call(hwnd, uintptr(unsafe.Pointer(&title[0])), uintptr(len(title)))
	if syscall.UTF16ToString(title[:]) != "WorkBuddy" {
		return 1
	}
	var pid uint32
	wbGetWindowPID.Call(hwnd, uintptr(unsafe.Pointer(&pid)))
	const processQueryLimitedInformation = 0x1000
	handle, err := syscall.OpenProcess(processQueryLimitedInformation, false, pid)
	if err != nil {
		return 1
	}
	defer syscall.CloseHandle(handle)
	var name [32768]uint16
	size := uint32(len(name))
	ok, _, _ := wbProcessPath.Call(uintptr(handle), 0, uintptr(unsafe.Pointer(&name[0])), uintptr(unsafe.Pointer(&size)))
	if ok == 0 || !strings.EqualFold(syscall.UTF16ToString(name[:size]), search.path) {
		return 1
	}
	search.window = hwnd
	return 0
}

func openWorkBuddy(ctx context.Context, path string) error {
	if err := ctx.Err(); err != nil {
		return err
	}
	search := workBuddyWindowSearch{path: path}
	wbEnumWindows.Call(wbEnumCallback, uintptr(unsafe.Pointer(&search)))
	if hwnd := search.window; hwnd != 0 {
		const swShow = 5
		const swRestore = 9
		show := uintptr(swShow)
		if minimized, _, _ := wbIsIconic.Call(hwnd); minimized != 0 {
			show = swRestore
		}
		if posted, _, _ := wbShowWindow.Call(hwnd, show); posted != 0 {
			wbSetForeground.Call(hwnd)
			return nil
		}
	}
	cmd := exec.Command(path)
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}
