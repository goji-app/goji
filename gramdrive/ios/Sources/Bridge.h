#include <stdint.h>
int32_t td_create_client_id(void);
void td_send(int32_t client_id, const char *request);
const char *td_receive(double timeout);
const char *td_execute(const char *request);
