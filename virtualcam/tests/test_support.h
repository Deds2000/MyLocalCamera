#pragma once

#include <iostream>

// Utilitario minimo de teste: acumula falhas e imprime a mensagem.
inline bool Expect(bool condition, const char* message) {
  if (!condition) {
    std::cerr << "FALHA: " << message << '\n';
  }
  return condition;
}
