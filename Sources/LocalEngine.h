#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
typedef struct YDModel YDModel;
typedef struct YDStop YDStop;
YDStop *yd_stop_create(void);
void yd_stop_request(YDStop *stop);
void yd_stop_destroy(YDStop *stop);
YDModel *yd_model_open(const char *path);
void yd_model_close(YDModel *model);
// 0 success, 1 cancelled, 2 context limit, 3 inference error, 4 output limit.
int yd_complete(YDModel *model, const char *prompt, const char *grammar, int max_tokens,
                YDStop *stop, char *output, int output_capacity);
#ifdef __cplusplus
}
#endif
