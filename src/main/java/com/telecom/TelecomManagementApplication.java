package com.telecom;

import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.boot.context.properties.ConfigurationPropertiesScan;
import org.springframework.scheduling.annotation.EnableScheduling;

// Điểm khởi động; Spring tìm các component trong com.telecom và package con.
@SpringBootApplication
@ConfigurationPropertiesScan
@EnableScheduling
public class TelecomManagementApplication {

    public static void main(String[] args) {
        SpringApplication.run(TelecomManagementApplication.class, args);
    }
}
