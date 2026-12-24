package configuration

import (
	"crypto/rand"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strconv"
	"time"
	"unicode/utf16"

	"github.com/syndtr/goleveldb/leveldb"
	"github.com/syndtr/goleveldb/leveldb/opt"
	"github.com/syndtr/goleveldb/leveldb/util"
)

// The official desktop already ships the translations. Without its first
// configuration fetch the renderer ignores desktop.localeOverride. Bootstrap
// only the language layer for the two pre-login/API-key cache scopes. Never
// import another machine's identifier, account data or feature assignments.
const (
	codexLayer   = "72216192"
	stableKey    = "statsig.stable_id.685440364"
	modifiedKey  = "statsig.last_modified_time.evaluations"
	originPrefix = "_app://-\x00"
)

var localeUUID = regexp.MustCompile("^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$")
var errLocaleSchema = errors.New("codex: unsupported desktop language cache")

func localeKeys(id string) []string {
	// SDK djb2/31 lookup index. The fixed, public "k:" + client label suffix
	// has length 52 and index 685440364 in both desktop builds (26.12).
	var keys []string
	for _, uid := range []string{"", "ua-" + id} {
		prefix := "uid:" + uid + "|cids:source_surface_stable_id-" + id + ",stableID-" + id + "|"
		var h uint32
		for i := 0; i < len(prefix); i++ {
			h = h*31 + uint32(prefix[i])
		}
		for range 52 {
			h *= 31
		}
		keys = append(keys, "statsig.cached.evaluations."+strconv.FormatUint(uint64(h+685440364), 10))
	}
	return keys
}

// Only read JSON values with Chromium's Latin-1 / UTF-16 string tags.
func localJSON(db *leveldb.DB, key string) ([]byte, error) {
	raw, err := db.Get([]byte(originPrefix+"\x01"+key), nil)
	if err == leveldb.ErrNotFound {
		return nil, nil
	}
	if err != nil {
		return nil, err
	}
	if len(raw) < 2 || len(raw) > 4<<20 {
		return nil, errLocaleSchema
	}
	switch raw[0] {
	case 1:
		runes := make([]rune, len(raw)-1)
		for i, c := range raw[1:] {
			runes[i] = rune(c)
		}
		return []byte(string(runes)), nil
	case 0:
		if len(raw)%2 != 1 {
			return nil, errLocaleSchema
		}
		chars := make([]uint16, len(raw)/2)
		for i := range chars {
			chars[i] = binary.LittleEndian.Uint16(raw[1+2*i:])
		}
		// Decode would silently replace an unpaired surrogate with U+FFFD.
		// A read/modify/write of that value could corrupt unrelated settings.
		for i := 0; i < len(chars); i++ {
			c := rune(chars[i])
			if !utf16.IsSurrogate(c) {
				continue
			}
			if i+1 >= len(chars) || utf16.DecodeRune(c, rune(chars[i+1])) == '\uFFFD' {
				return nil, errLocaleSchema
			}
			i++
		}
		return []byte(string(utf16.Decode(chars))), nil
	}
	return nil, errLocaleSchema
}

func putLocalJSON(batch *leveldb.Batch, key string, value any) error {
	raw, err := json.Marshal(value)
	if err != nil {
		return err
	}
	encoded := append([]byte{1}, raw...)
	for _, c := range raw {
		if c >= 128 {
			encoded = []byte{0}
			for _, unit := range utf16.Encode([]rune(string(raw))) {
				encoded = binary.LittleEndian.AppendUint16(encoded, unit)
			}
			break
		}
	}
	batch.Put([]byte(originPrefix+"\x01"+key), encoded)
	return nil
}

func localeEntry(raw []byte, id string, now int64) (map[string]any, error) {
	layers := map[string]any{}
	data := map[string]any{"hash_used": "djb2", "time": now, "has_updates": true, "feature_gates": map[string]any{}, "dynamic_configs": map[string]any{}, "layer_configs": layers}
	entry := map[string]any{"source": "Bootstrap", "stableID": id, "receivedAt": now}
	if raw != nil {
		var err error
		entry, err = decodeJSONObject(raw)
		if err != nil || entry["stableID"] != id {
			return nil, errLocaleSchema
		}
		text, ok := entry["data"].(string)
		if !ok {
			return nil, errLocaleSchema
		}
		data, err = decodeJSONObject([]byte(text))
		if err != nil || data["hash_used"] != "djb2" {
			return nil, errLocaleSchema
		}
		layers, ok = data["layer_configs"].(map[string]any)
		if !ok {
			return nil, errLocaleSchema
		}
	}
	if existing, ok := layers[codexLayer]; ok {
		layer, ok := existing.(map[string]any)
		if !ok {
			return nil, errLocaleSchema
		}
		settings, ok := layer["value"].(map[string]any)
		if !ok {
			return nil, errLocaleSchema
		}
		if settings["enable_i18n"] == true && settings["locale_source"] == "IDE" {
			return nil, nil
		}
		settings["enable_i18n"] = true
		settings["locale_source"] = "IDE"
	} else {
		layers[codexLayer] = map[string]any{
			"name": codexLayer, "id_type": "userID",
			"value":               map[string]any{"enable_i18n": true, "locale_source": "IDE"},
			"secondary_exposures": []string{}, "undelegated_secondary_exposures": []string{},
			"explicit_parameters": []string{"enable_i18n", "locale_source"},
		}
	}
	serialized, err := json.Marshal(data)
	if err != nil {
		return nil, err
	}
	entry["data"] = string(serialized)
	return entry, nil
}

func localeBatch(db *leveldb.DB, state fileSnapshot) (*leveldb.Batch, string, error) {
	batch := new(leveldb.Batch)
	var id string
	if state.Exists {
		var pref struct {
			ID string `json:"statsig-stable-id"`
		}
		if json.Unmarshal(state.Bytes, &pref) != nil || !localeUUID.MatchString(pref.ID) {
			return nil, "", errLocaleSchema
		}
		id = pref.ID
	}
	stable, err := localJSON(db, stableKey)
	if err != nil {
		return nil, "", err
	}
	if stable != nil {
		var current string
		if json.Unmarshal(stable, &current) != nil || !localeUUID.MatchString(current) || (id != "" && current != id) {
			return nil, "", errLocaleSchema
		}
		id = current
	} else {
		if id == "" {
			var b [16]byte
			rand.Read(b[:])
			b[6] = b[6]&0xf | 0x40
			b[8] = b[8]&0x3f | 0x80
			id = fmt.Sprintf("%x-%x-%x-%x-%x", b[:4], b[4:6], b[6:8], b[8:10], b[10:])
		}
		if err := putLocalJSON(batch, stableKey, id); err != nil {
			return nil, "", err
		}
	}
	index := map[string]any{}
	raw, err := localJSON(db, modifiedKey)
	if err != nil {
		return nil, "", err
	}
	if raw != nil {
		index, err = decodeJSONObject(raw)
		if err != nil {
			return nil, "", errLocaleSchema
		}
	}
	now := time.Now()
	changed := false
	for _, key := range localeKeys(id) {
		raw, err := localJSON(db, key)
		if err != nil {
			return nil, "", err
		}
		_, indexed := index[key]
		// A timestamp without a local value can refer to a full remote
		// evaluation in IndexedDB. Do not shadow it with a partial bootstrap.
		if raw == nil && indexed {
			continue
		}
		entry, err := localeEntry(raw, id, now.UnixMilli())
		if err != nil {
			return nil, "", err
		}
		if entry != nil {
			if err := putLocalJSON(batch, key, entry); err != nil {
				return nil, "", err
			}
		}
		if !indexed {
			index[key] = now.UnixMilli()
			changed = true
		}
	}
	if changed {
		if err := putLocalJSON(batch, modifiedKey, index); err != nil {
			return nil, "", err
		}
	}
	if batch.Len() != 0 {
		if err := addOriginMetadata(db, batch, now); err != nil {
			return nil, "", err
		}
	}
	return batch, id, nil
}

// Local Storage schema v1 records the byte count (excluding origin) and
// microseconds since 1601 in protobuf fields 2 and 1, respectively.
func addOriginMetadata(db *leveldb.DB, batch *leveldb.Batch, now time.Time) error {
	sizes := map[string]int{}
	it := db.NewIterator(util.BytesPrefix([]byte(originPrefix)), nil)
	defer it.Release()
	for it.Next() {
		sizes[string(it.Key())] = len(it.Value())
	}
	if err := it.Error(); err != nil {
		return err
	}
	if err := batch.Replay(localSizes(sizes)); err != nil {
		return err
	}
	total := 0
	for k, v := range sizes {
		total += len(k) - len(originPrefix) + v
	}
	stamp := binary.AppendUvarint([]byte{8}, uint64(now.UnixMicro()+11644473600000000))
	batch.Put([]byte("METAACCESS:app://-"), stamp)
	batch.Put([]byte("META:app://-"), binary.AppendUvarint(append(stamp, 16), uint64(total)))
	return nil
}

type localSizes map[string]int

func (s localSizes) Put(k, v []byte) { s[string(k)] = len(v) }
func (s localSizes) Delete(k []byte) { delete(s, string(k)) }

func (m *Manager) ensureCodexLocale(root string) error {
	statePath := filepath.Join(root, "statsig-state.json")
	state, err := m.snapshot(statePath, false)
	if err != nil {
		return err
	}
	if codexProfileBusy(root) {
		return nil // normal while Codex is running, retry on the next launch
	}
	dir := filepath.Join(root, "Default", "Local Storage", "leveldb")
	if _, err := os.Lstat(filepath.Join(root, "Default")); os.IsNotExist(err) {
		legacy := filepath.Join(root, "Local Storage", "leveldb")
		if info, e := os.Lstat(legacy); e == nil && info.IsDir() {
			dir = legacy
		}
	}
	// Use the same home-relative, no-follow directory traversal as config.toml.
	guard, err := m.openManagedFile(filepath.Join(dir, "LOCK"), true)
	if err != nil {
		return err
	}
	defer guard.close()
	entries, err := os.ReadDir(dir)
	if err != nil {
		return err
	}
	existing := false
	for _, entry := range entries {
		info, err := entry.Info()
		if err != nil || !info.Mode().IsRegular() || unsafeFilePerm(info.Mode()) {
			return ErrUnsafePath
		}
		if entry.Name() != "LOCK" {
			existing = true
		}
	}
	if existing {
		// Strict read-only preflight. Never repair, recreate, compact or even
		// rotate the log of a healthy, already seeded browser on detection.
		done, err := m.syncLocaleDB(dir, statePath, state, true, true)
		if err != nil || done {
			return err
		}
	}
	_, err = m.syncLocaleDB(dir, statePath, state, false, existing)
	return err
}

func (m *Manager) syncLocaleDB(dir, statePath string, state fileSnapshot, readOnly, existing bool) (done bool, result error) {
	// Use the library's native LOCK handle. Darwin flock conflicts with
	// Chromium's fcntl lock, Windows CreateFile denies sharing for writes.
	db, err := leveldb.OpenFile(dir, &opt.Options{ReadOnly: readOnly, ErrorIfMissing: existing, ErrorIfExist: !existing, Strict: opt.StrictAll})
	if err != nil {
		return false, err
	}
	defer func() { result = errors.Join(result, db.Close()) }()
	version, err := db.Get([]byte("VERSION"), nil)
	if existing && (err != nil || string(version) != "1") {
		return false, errLocaleSchema
	}
	batch, id, err := localeBatch(db, state)
	if err != nil {
		return false, err
	}
	if readOnly {
		return batch.Len() == 0 && state.Exists, nil
	}
	// The profile can take time to read. Respect opt-outs made in the meantime.
	if !m.wantsCodexChinese() || codexProfileBusy(filepath.Dir(statePath)) {
		return false, ErrPreconditionChanged
	}
	current, err := m.snapshot(statePath, false)
	if err != nil {
		return false, err
	}
	if current.SHA256 != state.SHA256 || current.Exists != state.Exists {
		return false, ErrPreconditionChanged
	}
	if !state.Exists {
		b, err := json.Marshal(map[string]string{"statsig-stable-id": id})
		if err != nil {
			return false, err
		}
		if err = m.atomicWriteCAS(statePath, b, 0600, state); err != nil {
			return false, err
		}
	}
	if !existing {
		batch.Put([]byte("VERSION"), []byte("1"))
	}
	if batch.Len() == 0 {
		return true, nil
	}
	return true, db.Write(batch, &opt.WriteOptions{Sync: true})
}
