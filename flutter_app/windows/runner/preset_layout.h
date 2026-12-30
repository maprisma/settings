#pragma once
#include <windows.h>
#include <string>

std::string CurrentWorkspace();

// Return the number of repositioned windows, or -1 on failure.
int ApplyWorkspaceLayout(const std::string& layout, int cap, double split,
                         int gap, const std::string& device,
                         const std::string& scope);
