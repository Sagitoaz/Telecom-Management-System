
package com.telecom.operations.service;

import org.springframework.stereotype.Component;

import java.util.concurrent.Semaphore;

@Component
public class ClaimAdmissionControl {

    private final Semaphore semaphore = new Semaphore(4);

    public boolean tryAcquire() {
        return semaphore.tryAcquire();
    }

    public void release() {
        semaphore.release();
    }
}
