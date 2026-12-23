// Prints the prime numbers below 100
#include "uart.h"

#define LIMIT 100

char not_prime[LIMIT];                      // start.S sets it to 0

int main(void) {
    for (int i = 2; i < LIMIT; i++) {
        if (not_prime[i]) continue;
        print_number(i);
        print_char(' ');
        for (int j = 2 * i; j < LIMIT; j += i) not_prime[j] = 1;
    }
    print("\r\n");
}
