// Sends back everything you type. For the board: nobody types in the simulation
#include "uart.h"

int main(void) {
    print("Type something: ");
    while (1) print_char(read_char());
}
