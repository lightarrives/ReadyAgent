package configuration

import (
	"bytes"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"testing"

	"github.com/syndtr/goleveldb/leveldb"
	"github.com/syndtr/goleveldb/leveldb/opt"
)

func requireFixturePath(t *testing.T, home, path string) {
	t.Helper()
	rel, err := filepath.Rel(home, path)
	if err != nil || !filepath.IsLocal(rel) || rel == "." {
		t.Fatal("test path outside temporary home")
	}
}

// Simulate a missing cache without recursively deleting a resolved profile.
// Only testing.T owns cleanup of the temporary tree.
func moveFixtureCache(t *testing.T, home, path string) {
	t.Helper()
	requireFixturePath(t, home, path)
	resolved, err := filepath.EvalSymlinks(path)
	if err != nil {
		t.Fatal(err)
	}
	base, err := filepath.EvalSymlinks(home)
	if err != nil {
		t.Fatal(err)
	}
	requireFixturePath(t, base, resolved)
	if err := os.Rename(path, filepath.Join(home, "old-cache")); err != nil {
		t.Fatal(err)
	}
}

func localeFixture(t *testing.T) (*globalFixture, string, string) {
	t.Helper()
	f := newGlobalFixture(t)
	t.Setenv("APPDATA", filepath.Join(f.home, "AppData", "Roaming"))
	t.Setenv("LOCALAPPDATA", filepath.Join(f.home, "AppData", "Local"))
	f.switchTo(t, TargetCodexCLI)
	root := f.manager.codexLocaleRoot()
	requireFixturePath(t, f.home, root)
	return f, filepath.Join(root, "statsig-state.json"), filepath.Join(root, "Default", "Local Storage", "leveldb")
}

func localeDB(t *testing.T, path string, ro bool) *leveldb.DB {
	t.Helper()
	d, err := leveldb.OpenFile(path, &opt.Options{ReadOnly: ro, Strict: opt.StrictAll})
	if err != nil {
		t.Fatal(err)
	}
	return d
}

func TestCodexOfflineLocale(t *testing.T) {
	f, path, dir := localeFixture(t)
	m := f.manager
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	state := mustReadFile(t, path)
	var pref map[string]string
	if json.Unmarshal(state, &pref) != nil || !localeUUID.MatchString(pref["statsig-stable-id"]) {
		t.Fatal("missing stable id")
	}
	db := localeDB(t, dir, true)
	for _, key := range localeKeys(pref["statsig-stable-id"]) {
		data, err := localJSON(db, key)
		if err != nil || !bytes.Contains(data, []byte(`"enable_i18n\":true`)) || !bytes.Contains(data, []byte(`"locale_source\":\"IDE`)) {
			t.Fatal("missing language layer", err)
		}
	}
	db.Close()
	before := mustReadFile(t, filepath.Join(dir, "CURRENT"))
	if err := m.ensureCodexLocale(filepath.Dir(path)); err != nil {
		t.Fatal(err)
	}
	if !bytes.Equal(before, mustReadFile(t, filepath.Join(dir, "CURRENT"))) {
		t.Fatal("redundant write")
	}
	moveFixtureCache(t, f.home, dir)
	m.EnsureDesktopLanguage(TargetCodexDesktop)
	if !bytes.Equal(state, mustReadFile(t, path)) {
		t.Fatal("changed identifier on upgrade")
	}
	db = localeDB(t, dir, true)
	defer db.Close()
	if v, e := localJSON(db, stableKey); e != nil || !bytes.Contains(v, []byte(pref["statsig-stable-id"])) {
		t.Fatal("did not recreate cache")
	}
}

func TestCodexExistingLocale(t *testing.T) {
	f, path, dir := localeFixture(t)
	const id = "00000000-0000-4000-8000-000000000001"
	state := []byte(`{"statsig-stable-id":"` + id + `","other":123}`)
	mustWriteFile(t, path, state, 0600)
	keys := localeKeys(id)
	if keys[0] != "statsig.cached.evaluations.2054674050" || keys[1] != "statsig.cached.evaluations.883956564" {
		t.Fatal("unexpected JS cache keys")
	}
	db := localeDB(t, dir, false)
	batch := new(leveldb.Batch)
	batch.Put([]byte("VERSION"), []byte("1"))
	putLocalJSON(batch, "other", "中文")
	putLocalJSON(batch, modifiedKey, map[string]int{keys[1]: 1234, "unrelated": 123})
	putLocalJSON(batch, keys[0], map[string]any{"stableID": id, "data": `{"hash_used":"djb2","layer_configs":{"72216192":{"value":{"extra":123,"enable_i18n":false}}},"other":9007199254740993}`})
	if err := db.Write(batch, nil); err != nil {
		t.Fatal(err)
	}
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if v, _ := localJSON(db, stableKey); v != nil {
		t.Fatal("modified open database")
	}
	db.Close()
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if !bytes.Equal(state, mustReadFile(t, path)) {
		t.Fatal("overwrote identity")
	}
	db = localeDB(t, dir, true)
	defer db.Close()
	if v, _ := localJSON(db, "other"); string(v) != `"中文"` {
		t.Fatal("lost user data")
	}
	if v, _ := localJSON(db, keys[0]); !bytes.Contains(v, []byte("9007199254740993")) || !bytes.Contains(v, []byte("extra")) || !bytes.Contains(v, []byte("locale_source")) {
		t.Fatal("bad merge")
	}
	if v, _ := localJSON(db, keys[1]); v != nil {
		t.Fatal("shadowed IndexedDB")
	}
	if v, _ := localJSON(db, modifiedKey); !bytes.Contains(v, []byte("unrelated")) {
		t.Fatal("lost unrelated index")
	}
}

func TestCodexLocaleInvalid(t *testing.T) {
	f, path, dir := localeFixture(t)
	mustWriteFile(t, path, []byte("{invalid"), 0600)
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if string(mustReadFile(t, path)) != "{invalid" {
		t.Fatal("replaced bad state")
	}
	if err := os.Remove(path); err != nil {
		t.Fatal(err)
	}
	db := localeDB(t, dir, false)
	if err := db.Put([]byte("VERSION"), []byte("2"), nil); err != nil {
		t.Fatal(err)
	}
	db.Close()
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("unknown schema mutated")
	}
}

func TestCodexLocaleLiveAndStaleLocks(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("macOS browser singleton")
	}
	f, path, _ := localeFixture(t)
	root := filepath.Dir(path)
	if err := os.MkdirAll(root, 0700); err != nil {
		t.Fatal(err)
	}
	lock := filepath.Join(root, "SingletonLock")
	host, err := os.Hostname()
	if err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(host+"-"+strconv.Itoa(os.Getpid()), lock); err != nil {
		t.Fatal(err)
	}
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if _, err = os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("live profile changed")
	}
	if err = os.Remove(lock); err != nil {
		t.Fatal(err)
	}
	if err = os.Symlink(host+"-2147483647", lock); err != nil {
		t.Fatal(err)
	}
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if _, err = os.Stat(path); err != nil {
		t.Fatal("migration not retried", err)
	}
	if _, err = os.Readlink(lock); err != nil {
		t.Fatal("deleted browser lock")
	}
}

func TestCodexLocaleIgnoresSymlinkAndManualPreference(t *testing.T) {
	f, path, dir := localeFixture(t)
	mustWriteFile(t, f.codexPath, append(mustReadFile(t, f.codexPath), []byte("[desktop]\nlocaleOverride='ja-JP'\n")...), 0600)
	f.manager.EnsureDesktopLanguage(TargetCodexDesktop)
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("unexpected bootstrap")
	}
	if runtime.GOOS == "windows" {
		return
	}
	if err := os.MkdirAll(dir, 0700); err != nil {
		t.Fatal(err)
	}
	if err := os.Symlink(f.codexPath, filepath.Join(dir, "LOCK")); err != nil {
		t.Fatal(err)
	}
	if err := f.manager.ensureCodexLocale(filepath.Dir(path)); err == nil {
		t.Fatal("followed symlink")
	}
}

func TestCodexLocaleRejectsBrokenStrings(t *testing.T) {
	_, _, dir := localeFixture(t)
	db := localeDB(t, dir, false)
	defer db.Close()
	key := []byte(originPrefix + "\x01" + stableKey)
	for _, raw := range [][]byte{{2, 'x'}, {0, 0}, {0, 0, 0xd8}, {0, 0, 0xdc}, {0, 0, 0xd8, 'a', 0}} {
		if err := db.Put(key, raw, nil); err != nil {
			t.Fatal(err)
		}
		if _, err := localJSON(db, stableKey); err != errLocaleSchema {
			t.Fatalf("malformed string accepted: %x", raw)
		}
	}
	if err := db.Put(key, []byte{0, 0x3d, 0xd8, 0, 0xde}, nil); err != nil {
		t.Fatal(err)
	}
	if raw, err := localJSON(db, stableKey); err != nil || string(raw) != "\U0001F600" {
		t.Fatal("valid surrogate pair rejected", err)
	}
}

func TestCodexLocaleRechecksPreferenceBeforeWrite(t *testing.T) {
	f, path, dir := localeFixture(t)
	mustWriteFile(t, f.codexPath, append(mustReadFile(t, f.codexPath), []byte("[desktop]\nlocaleOverride='zh-CN'\n")...), 0600)
	if !f.manager.wantsCodexChinese() {
		t.Fatal("missing initial preference")
	}
	db := localeDB(t, dir, false)
	if err := db.Put([]byte("VERSION"), []byte("1"), nil); err != nil {
		t.Fatal(err)
	}
	db.Close()
	mustWriteFile(t, f.codexPath, bytes.Replace(mustReadFile(t, f.codexPath), []byte("zh-CN"), []byte("en-US"), 1), 0600)
	if err := f.manager.ensureCodexLocale(filepath.Dir(path)); !errors.Is(err, ErrPreconditionChanged) {
		t.Fatalf("concurrent opt-out: %v", err)
	}
	if _, err := os.Stat(path); !os.IsNotExist(err) {
		t.Fatal("wrote identity after opt-out")
	}
	db = localeDB(t, dir, true)
	defer db.Close()
	if b, err := localJSON(db, stableKey); err != nil || b != nil {
		t.Fatal("wrote cache after opt-out")
	}
}
