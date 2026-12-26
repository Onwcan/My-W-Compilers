/* A server that only this PC could reach, so Windows Firewall doesn't ask. It stops at once. */
#include <stdio.h>
#include <winsock2.h>

int main(void)
{
    WSADATA data;
    struct sockaddr_in address = {0};
    if (WSAStartup(MAKEWORD(2, 2), &data))
        return 1;
    SOCKET s = socket(AF_INET, SOCK_STREAM, 0);
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    if (bind(s, (struct sockaddr *)&address, sizeof address) || listen(s, 1))
        return 2;
    puts("listening");
    closesocket(s);
    WSACleanup();
    return 0;
}
