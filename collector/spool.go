package main

import (
	"bufio"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
)

const (
	segments          = 16
	recordsPerSegment = 128
	maxRecord         = 25 * 1024 // a 4096-byte serial line can expand 6x in JSON
	batchSize         = 64
)

type spool struct {
	dir   string
	lock  *os.File
	owner bool
	gate  sync.Mutex
}

func openSpool(dir string) (*spool, error) {
	f, err := os.OpenFile(filepath.Join(dir, "writer.lock"), os.O_RDWR|os.O_CREATE, 0600)
	if err != nil {
		return nil, err
	}
	s := &spool{dir: dir, lock: f}
	if err := s.claim(); err != nil {
		s.close()
		return nil, err
	}
	return s, nil
}

func (s *spool) close() { s.lock.Close() }

func (s *spool) claim() error {
	err := syscall.Flock(int(s.lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB)
	if errors.Is(err, syscall.EWOULDBLOCK) {
		return nil
	}
	if err != nil {
		return err
	}
	s.owner = true
	return s.guard(func() error {
		files, err := s.files()
		if err != nil || len(files) == 0 {
			return err
		}
		// An interrupted write can leave a final row without its newline. Do
		// not emit it or concatenate the next process's first record to it.
		path := s.name(files[len(files)-1])
		f, err := os.OpenFile(path, os.O_RDWR, 0600)
		if err != nil {
			return err
		}
		defer f.Close()
		r := bufio.NewReaderSize(f, maxRecord)
		var offset int64
		for {
			line, err := r.ReadSlice('\n')
			if err == io.EOF {
				if len(line) == 0 {
					return nil
				}
				fmt.Fprintln(os.Stderr, "blackbox-pi: discarded incomplete final spool row")
				if err := f.Truncate(offset); err != nil {
					return err
				}
				return f.Sync()
			}
			if err != nil {
				return err
			}
			offset += int64(len(line))
		}
	})
}

// The gate covers only disk access. No SSH client holds it during network I/O.
// Separate file descriptions also mediate readers in other SSH processes.
func (s *spool) guard(fn func() error) error {
	s.gate.Lock()
	defer s.gate.Unlock()
	f, err := os.OpenFile(filepath.Join(s.dir, "spool.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer f.Close()
	if err := syscall.Flock(int(f.Fd()), syscall.LOCK_EX); err != nil {
		return err
	}
	return fn()
}

func (s *spool) files() ([]uint64, error) {
	entries, err := os.ReadDir(s.dir)
	if err != nil {
		return nil, err
	}
	var numbers []uint64
	for _, entry := range entries {
		name := entry.Name()
		if len(name) != 26 || !strings.HasSuffix(name, ".jsonl") {
			continue
		}
		id, err := strconv.ParseUint(name[:20], 10, 64)
		if err != nil || id == 0 || (id-1)%recordsPerSegment != 0 {
			continue
		}
		if !entry.Type().IsRegular() {
			return nil, errors.New("unexpected spool file type")
		}
		numbers = append(numbers, id)
	}
	sort.Slice(numbers, func(i, j int) bool { return numbers[i] < numbers[j] })
	return numbers, nil
}

func (s *spool) name(start uint64) string {
	return filepath.Join(s.dir, fmt.Sprintf("%020d.jsonl", start))
}
func segmentOf(seq uint64) uint64 { return (seq-1)/recordsPerSegment*recordsPerSegment + 1 }

type wireRow struct {
	seq   uint64
	bytes []byte
}

func (s *spool) scan(start, after uint64, remaining int) ([]wireRow, error) {
	f, err := os.Open(s.name(start))
	if err != nil {
		return nil, err
	}
	defer f.Close()
	var rows []wireRow
	r := bufio.NewReaderSize(f, maxRecord)
	for seq := start; ; seq++ {
		b, err := r.ReadSlice('\n')
		if err == io.EOF {
			break
		}
		if err != nil {
			return nil, err
		}
		if seq-start >= recordsPerSegment {
			return nil, errors.New("oversized spool segment")
		}
		if seq <= after {
			continue
		}
		var row struct {
			Seq uint64 `json:"seq"`
		}
		if json.Unmarshal(b, &row) != nil || row.Seq != seq {
			return nil, fmt.Errorf("corrupt spool at seq %d", seq)
		}
		rows = append(rows, wireRow{seq, append([]byte(nil), b...)})
		if len(rows) == remaining {
			break
		}
	}
	return rows, nil
}

func (s *spool) last() (sample, error) {
	var result sample
	err := s.guard(func() error {
		files, err := s.files()
		if err != nil {
			return err
		}
		for i := len(files) - 1; i >= 0; i-- {
			records, err := s.scan(files[i], 0, recordsPerSegment)
			if err != nil {
				return err
			}
			if len(records) > 0 {
				return json.Unmarshal(records[len(records)-1].bytes, &result)
			}
		}
		return nil
	})
	return result, err
}

func (s *spool) after(seq uint64) ([]wireRow, error) {
	var rows []wireRow
	err := s.guard(func() error {
		files, err := s.files()
		if err != nil {
			return err
		}
		for _, start := range files {
			if start+recordsPerSegment-1 <= seq {
				continue
			}
			block, err := s.scan(start, seq, batchSize-len(rows))
			if err != nil {
				return err
			}
			rows = append(rows, block...)
			if len(rows) >= batchSize {
				break
			}
		}
		return nil
	})
	return rows, err
}

func (s *spool) append(batch []sample) error {
	if !s.owner {
		return errors.New("spool owned by another collector")
	}
	if len(batch) == 0 {
		return nil
	}
	return s.guard(func() error {
		for len(batch) > 0 {
			start := segmentOf(batch[0].Seq)
			size := min(len(batch), int(start+recordsPerSegment-batch[0].Seq))
			f, err := os.OpenFile(s.name(start), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0600)
			if err != nil {
				return err
			}
			err = writeBatch(f, batch[:size])
			closeErr := f.Close()
			if err != nil {
				return err
			}
			if closeErr != nil {
				return closeErr
			}
			if batch[0].Seq == start {
				files, err := s.files()
				if err != nil {
					return err
				}
				for len(files) > segments {
					if err := os.Remove(s.name(files[0])); err != nil {
						return err
					}
					files = files[1:]
				}
				dir, err := os.Open(s.dir)
				if err != nil {
					return err
				}
				err = dir.Sync()
				dir.Close()
				if err != nil {
					return err
				}
			}
			batch = batch[size:]
		}
		return nil
	})
}

func writeBatch(f *os.File, rows []sample) error {
	w := bufio.NewWriterSize(f, 32768)
	for _, row := range rows {
		b, err := json.Marshal(row)
		if err != nil {
			return err
		}
		if len(b)+1 > maxRecord {
			return errors.New("oversized JSON sample")
		}
		if _, err := w.Write(append(b, '\n')); err != nil {
			return err
		}
	}
	if err := w.Flush(); err != nil {
		return err
	}
	return f.Sync()
}
