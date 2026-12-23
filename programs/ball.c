#include "uart.h"

static void move_to(int x, int y) {     // The top left corner is 1, 1
    print("\x1b[");
    print_number(y);
    print_char(';');
    print_number(x);
    print_char('H');
}

int main(void) {
    int x = 1, y = 1, dx = 1, dy = 1;

    print("\x1b[2J\x1b[?25l");          // Clear the screen, hide the cursor

    while (1) {
        move_to(x, y);
        print_char(' ');                // Erase the old ball

        if (x + dx < 1 || x + dx > 80) dx = -dx;
        if (y + dy < 1 || y + dy > 24) dy = -dy;
        x += dx;
        y += dy;

        move_to(x, y);
        print_char('O');

        for (volatile int i = 0; i < 30000; i++);     // Wait
    }
}