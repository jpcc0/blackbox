//go:build !linux

package main

import (
	"context"
	"errors"
)

func serialOnce(context.Context, options, func(sample)) error {
	return errors.New("Pi serial requires Linux")
}
