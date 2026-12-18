/*
 * Copyright 2026 Sercan Firat, Nivogli
 * SPDX-License-Identifier: Apache-2.0
 *
 * Stands in for Mesa's util/log.h so the synced warp files build unchanged.
 */
#ifndef NIVOVK_FGWARP_UTIL_LOG_H
#define NIVOVK_FGWARP_UTIL_LOG_H 1
#include <stdio.h>
#define mesa_logw(fmt, ...) fprintf(stderr, "[nivovk-fgwarp] " fmt "\n", ##__VA_ARGS__)
#define mesa_loge(fmt, ...) fprintf(stderr, "[nivovk-fgwarp] error: " fmt "\n", ##__VA_ARGS__)
#endif
