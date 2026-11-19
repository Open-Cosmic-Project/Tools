#include "LogEngine.h"
#include <iostream>
#include <sstream>

namespace logengine {

Logger::Logger(const std::string& file_path, bool also_stdout)
    : also_stdout_(also_stdout)
{
    if (file_path != "stdout" && !file_path.empty()) {
        file_out_.open(file_path, std::ios::out | std::ios::app);
        if (!file_out_) {
            std::cerr << "logengine: no se pudo abrir archivo de log '" << file_path << "', redirigiendo a consola\n";
            also_stdout_ = true;
        }
    } else {
        also_stdout_ = true;
    }
}

Logger::~Logger() {
    if (file_out_.is_open()) {
        file_out_.flush();
        file_out_.close();
    }
}

void Logger::log(Level level, const std::string& message) {
    std::lock_guard<std::mutex> lock(mtx_);
    const std::string ts = timestamp();
    const std::string lvl_str = level_to_string(level);

    if (file_out_.is_open()) {
        file_out_ << ts << " [" << lvl_str << "] " << message << "\n";
        file_out_.flush();
    }

    if (also_stdout_) {
        const char* color_code = "\033[0m";
        switch (level) {
            case Level::DEBUG: color_code = "\033[90m"; break;
            case Level::INFO:  color_code = "\033[32m"; break;
            case Level::WARN:  color_code = "\033[33m"; break;
            case Level::ERROR: color_code = "\033[31m"; break;
        }

        std::cout << "\033[90m" << ts << "\033[0m "
                  << color_code << "[" << lvl_str << "]\033[0m "
                  << message << "\n";
        std::cout.flush();
    }
}

std::string Logger::level_to_string(Level lvl) const {
    switch (lvl) {
        case Level::DEBUG: return "DEBUG";
        case Level::INFO:  return "INFO";
        case Level::WARN:  return "WARN";
        case Level::ERROR: return "ERROR";
    }
    return "UNKNOWN";
}

std::string Logger::timestamp() const {
    using namespace std::chrono;
    auto now = system_clock::now();
    auto itt = system_clock::to_time_t(now);
    std::tm tm_buf{};
    localtime_r(&itt, &tm_buf);
    auto ms = duration_cast<milliseconds>(now.time_since_epoch()) % 1000;
    std::ostringstream oss;
    oss << std::put_time(&tm_buf, "%Y-%m-%d %H:%M:%S")
        << '.' << std::setfill('0') << std::setw(3) << ms.count();
    return oss.str();
}

} // namespace logengine

int main(int argc, char* argv[]) {
    std::string log_path = "stdout";
    bool tee = true;

    for (int i = 1; i < argc; ++i) {
        std::string arg = argv[i];
        if (arg == "--no-stdout") {
            tee = false;
        } else if (arg == "--stdout") {
            log_path = "stdout";
        } else if (arg.rfind("--file=", 0) == 0) {
            log_path = arg.substr(7);
        } else if (!arg.empty() && arg[0] != '-') {
            log_path = arg;
        }
    }

    logengine::Logger logger(log_path, tee);
    logger.info("Motor de logs CosmicOS iniciado en tiempo real");

    std::string line;
    while (std::getline(std::cin, line)) {
        if (line.empty()) {
            continue;
        }

        if (line.rfind("DEBUG", 0) == 0 && line.size() > 5) {
            logger.debug(line.substr(6));
        } else if (line.rfind("WARN", 0) == 0 && line.size() > 4) {
            logger.warn(line.substr(5));
        } else if (line.rfind("ERROR", 0) == 0 && line.size() > 5) {
            logger.error(line.substr(6));
        } else if (line.rfind("INFO", 0) == 0 && line.size() > 4) {
            logger.info(line.substr(5));
        } else {
            logger.info(line);
        }
    }

    logger.info("Motor de logs CosmicOS finalizado");
    return 0;
}
