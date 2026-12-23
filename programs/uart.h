// Text to and from the PC. The registers are described in docs/mmio.md
#ifndef UART_H
#define UART_H

#define UART ((volatile unsigned *)0x04000000)

static inline void print_char(char c) {
    while (!(UART[1] & 0x10000)) {}         // Wait for room
    UART[3] = (unsigned char)c;
}

static inline void print(const char *s) {
    for (; *s; s++) print_char(*s);
}

static inline void print_number(unsigned n) {
    char digits[10];                        // The lowest digit first
    int count = 0;
    do {
        digits[count++] = '0' + n % 10;
        n /= 10;
    } while (n);
    while (count) print_char(digits[--count]);
}

static inline char read_char(void) {
    unsigned c;
    do c = UART[2]; while (c & 0x100);      // Wait for a letter
    return (char)c;
}

#endif
